# ==========================================================
#  Despliegue de componentes PixelPOS  (para el agente, método Tarea programada)
#
#  DESPLIEGUE (normal):
#   1. Toma el .zip indicado con -Zip (o el más reciente de D:\Despliegues).
#   2. Lo descomprime en una carpeta temporal.
#   3. Detiene servicios y cierra las aplicaciones que bloquean los archivos.
#   4. RESPALDO (backup) con todo cerrado, en D:\Despliegues\_backup\<id>:
#        - copia los archivos de D:\PixelPos que se van a REEMPLAZAR,
#        - anota los que se van a AGREGAR (nuevos).
#   5. FUSIONA el contenido en D:\PixelPos (robocopy /E /IS):
#        - reemplaza los archivos/carpetas con el mismo nombre,
#        - agrega los nuevos,
#        - NO borra ni toca los demás archivos que ya existían.
#   6. Reinicia los servicios (NO reabre aplicaciones: la tienda las abre a mano).
#
#  ROLLBACK (con -Rollback): regresa al último respaldo:
#        detiene servicios/apps -> restaura los reemplazados -> borra los agregados
#        -> reinicia servicios.
#
#  Corre como SYSTEM, sin ventana. Todo se registra para trazabilidad.
#  Códigos de salida:  0 = OK | 1 = error | 2 = no hay .zip / no hay respaldo
# ==========================================================
param(
    [string]$Zip = '',                 # ruta exacta del .zip a desplegar (vacío = el más reciente de D:\Despliegues)
    [switch]$ConImpresionEtiqueta,     # tiendas Papa Johns: el aviso incluye ImpresionEtiqueta
    [switch]$Rollback                  # revertir al último respaldo en lugar de desplegar
)

# ---------------- CONFIGURACIÓN (ajuste si cambia algo) ----------------
$Destino        = 'D:\PixelPos'                                 # carpeta destino a fusionar
$ZipDir         = 'D:\Despliegues'                              # dónde buscar el .zip
$BackupRoot     = 'D:\Despliegues\_backup'                      # respaldos para rollback
$Servicios      = @('APILocalService', 'ASSA_Comanda', 'ASSA_Sovos', 'ASSA_KioskoNGR')  # servicios (orden de reinicio)
$DetenerSpooler = $true                                         # detener/reiniciar la cola de impresión
$Procesos       = @('ASSA_TPickUp', 'ASSA_ImpresionEtiqueta', 'impPixel', 'Pixelpos', 'PixelBackUpSe', 'PixelRemote', 'SYSTEMSET', 'RepSrv')  # .exe a cerrar
$EsperaSeg      = 60                                            # espera máxima por servicio
# -----------------------------------------------------------------------

$ErrorActionPreference = 'Continue'
Add-Type -AssemblyName System.ServiceProcess
$Espera  = New-TimeSpan -Seconds $EsperaSeg
$Errores = 0

$LogDir = Join-Path $env:ProgramData 'ReinicioServicios'
try { if (-not (Test-Path $LogDir)) { New-Item -ItemType Directory -Path $LogDir -Force -ErrorAction Stop | Out-Null } } catch { $LogDir = $env:TEMP }
$LogFile = Join-Path $LogDir ('Despliegue_{0}.log' -f (Get-Date -Format 'yyyyMMdd_HHmmss'))

function Log([string]$m) {
    $l = '[{0}] {1}' -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $m
    [Console]::Out.WriteLine($l)
    try { Add-Content -Path $LogFile -Value $l -ErrorAction Stop } catch {}
}
function Msg($err) { $e = $err.Exception; while ($e.InnerException) { $e = $e.InnerException }; return $e.Message }
function Pid-Servicio([string]$n) { $w = Get-WmiObject Win32_Service -Filter ("Name='{0}'" -f $n) -ErrorAction SilentlyContinue; if ($w) { [int]$w.ProcessId } else { 0 } }
# Un servicio que no existe en esta tienda (varía por marca) se OMITE, no cuenta como error.
function Existe-Servicio([string]$n) { return [bool](Get-Service -Name $n -ErrorAction SilentlyContinue) }

function Detener([string]$n) {
    if (-not (Existe-Servicio $n)) { Log "[$n] NO EXISTE en esta tienda (se omite)."; return $true }
    $svc = New-Object System.ServiceProcess.ServiceController($n)
    try { $svc.Refresh() } catch {}
    if ($svc.Status -eq 'Stopped') { Log "[$n] Ya estaba DETENIDO."; return $true }
    Log "[$n] DETENIENDO..."
    try { if ($svc.Status -ne 'StopPending') { $svc.Stop() } } catch { Log "[$n] Aviso: $(Msg $_)" }
    try { $svc.WaitForStatus('Stopped', $Espera); Log "[$n] DETENIDO."; return $true }
    catch {
        $p = Pid-Servicio $n
        if ($p -gt 0) {
            Log "[$n] No se detuvo en $EsperaSeg s. Forzando cierre PID $p..."
            try { Stop-Process -Id $p -Force -ErrorAction Stop; Start-Sleep 3; Log "[$n] Proceso finalizado."; return $true }
            catch { Log "[$n] ERROR al forzar: $(Msg $_)"; return $false }
        }
        Log "[$n] ERROR: no se detuvo."; return $false
    }
}
function Iniciar([string]$n) {
    if (-not (Existe-Servicio $n)) { Log "[$n] NO EXISTE en esta tienda (se omite)."; return }
    $svc = New-Object System.ServiceProcess.ServiceController($n)
    try { $svc.Refresh() } catch {}
    if ($svc.Status -eq 'Running') { Log "[$n] Ya estaba EN EJECUCION."; return }
    Log "[$n] INICIANDO..."
    try { if ($svc.Status -ne 'StartPending') { $svc.Start() }; $svc.WaitForStatus('Running', $Espera); Log "[$n] INICIADO." }
    catch { Log "[$n] ERROR al iniciar: $(Msg $_)"; $script:Errores++ }
}

# Lista de servicios en el orden de reinicio pedido: spooler primero.
$svcList = @()
if ($DetenerSpooler) { $svcList += 'spooler' }
$svcList += $Servicios

function Detener-Todo {
    Log '---------- Deteniendo servicios ----------'
    # para detener da igual el orden; usamos la misma lista
    foreach ($n in $svcList) { if (-not (Detener $n)) { $script:Errores++ } }
    Log '---------- Cerrando aplicaciones ----------'
    foreach ($p in $Procesos) {
        $procs = @(Get-Process -Name $p -ErrorAction SilentlyContinue)
        if ($procs.Count -eq 0) { Log "[$p] no estaba en ejecucion."; continue }
        try { Stop-Process -Name $p -Force -ErrorAction Stop; Log "[$p] cerrado ($($procs.Count) proceso(s))." }
        catch { Log "[$p] ERROR al cerrar: $(Msg $_)"; $script:Errores++ }
    }
    Start-Sleep -Seconds 3   # dar tiempo a que se liberen los archivos
}
function Iniciar-Todo {
    Log '---------- Reiniciando servicios ----------'
    foreach ($n in $svcList) { Iniciar $n }   # spooler, APILocalService, ASSA_Comanda, ASSA_Sovos, ASSA_KioskoNGR
}
function Verificar {
    Start-Sleep -Seconds 4
    $fallos = 0
    foreach ($n in $svcList) {
        if (-not (Existe-Servicio $n)) { continue }   # no instalado en esta tienda: no es fallo
        $svc = New-Object System.ServiceProcess.ServiceController($n)
        try { $svc.Refresh() } catch { continue }
        if ($svc.Status -eq 'Running') { Log "[$n] OK - EN EJECUCION" } else { Log "[$n] FALLO - Estado: $($svc.Status)"; $fallos++ }
    }
    return $fallos
}
function Aviso-Reabrir {
    $apps = @('impPixel')
    if ($ConImpresionEtiqueta) { $apps += 'ImpresionEtiqueta' }
    $txt = ($apps -join ', ')
    Log '*********************************************************'
    Log ("ACCION REQUERIDA EN TIENDA: reabrir manualmente -> {0}" -f $txt)
    Log '*********************************************************'
    return $txt
}

# ==========================================================
#  ROLLBACK
# ==========================================================
if ($Rollback) {
    Log '==================== INICIO ROLLBACK ===================='
    Log ("Equipo: {0} | Destino: {1}" -f $env:COMPUTERNAME, $Destino)
    $punt = Join-Path $BackupRoot '_ultimo.txt'
    if (-not (Test-Path $punt)) { Log "No hay respaldo para revertir (falta $punt)."; exit 2 }
    $id = (Get-Content -LiteralPath $punt -Raw -ErrorAction SilentlyContinue)
    if ($id) { $id = $id.Trim() }
    $bdir = Join-Path $BackupRoot $id
    if (-not $id -or -not (Test-Path $bdir)) { Log "El respaldo indicado no existe: $bdir"; exit 2 }
    Log ("Respaldo a restaurar: {0}" -f $bdir)

    Detener-Todo

    # restaurar los archivos que se habían reemplazado
    $rep = Join-Path $bdir 'reemplazados'
    if (Test-Path $rep) {
        Log "---------- Restaurando archivos reemplazados ----------"
        $rcLog = Join-Path $LogDir ('rollback_{0}.log' -f (Get-Date -Format 'yyyyMMdd_HHmmss'))
        & robocopy.exe $rep $Destino /E /IS /R:2 /W:3 /NP /NDL /NFL /LOG:$rcLog | Out-Null
        $rc = $LASTEXITCODE
        Log ("robocopy (restaurar) termino con codigo {0} ({1})." -f $rc, $(if ($rc -lt 8) { 'OK' } else { 'con errores' }))
        if ($rc -ge 8) { $Errores++ }
    } else { Log "El respaldo no tenia archivos reemplazados (nada que restaurar)." }

    # borrar los archivos que se habían agregado como nuevos
    $addList = Join-Path $bdir 'agregados.txt'
    $borrados = 0; $noBorrados = 0
    if (Test-Path $addList) {
        Log "---------- Quitando archivos agregados por el despliegue ----------"
        foreach ($rel in @(Get-Content -LiteralPath $addList -ErrorAction SilentlyContinue)) {
            $rel = ($rel -as [string])
            if (-not $rel -or -not $rel.Trim()) { continue }
            $f = Join-Path $Destino $rel.Trim()
            if (Test-Path -LiteralPath $f) {
                try { Remove-Item -LiteralPath $f -Force -ErrorAction Stop; $borrados++ }
                catch { Log ("No se pudo borrar {0}: {1}" -f $f, (Msg $_)); $noBorrados++ }
            }
        }
        Log ("Agregados quitados: {0} (no se pudieron: {1})." -f $borrados, $noBorrados)
    } else { Log "El respaldo no tenia lista de agregados." }

    Iniciar-Todo
    $fallos = Verificar
    $apps = Aviso-Reabrir

    # marcar el respaldo como ya revertido para no reaplicarlo
    try { Move-Item -LiteralPath $punt -Destination (Join-Path $BackupRoot ('_revertido_{0}.txt' -f $id)) -Force -ErrorAction Stop } catch {}

    Log "Log: $LogFile"
    if ($Errores -gt 0 -or $noBorrados -gt 0) { Log ("RESULTADO: ROLLBACK con {0} aviso(s). Reabrir en tienda: {1}" -f ($Errores + $noBorrados), $apps); exit 1 }
    if ($fallos -gt 0)  { Log ("RESULTADO: ROLLBACK aplicado, pero {0} servicio(s) no quedaron en ejecucion. Reabrir en tienda: {1}" -f $fallos, $apps); exit 1 }
    Log ("RESULTADO: ROLLBACK COMPLETADO. Reabrir en tienda: {0}" -f $apps)
    exit 0
}

# ==========================================================
#  DESPLIEGUE NORMAL
# ==========================================================
Log '==================== INICIO DESPLIEGUE ===================='
Log ("Equipo: {0} | Destino: {1}" -f $env:COMPUTERNAME, $Destino)

# ---------- 1. localizar el .zip ----------
if ($Zip) {
    if (-not (Test-Path -LiteralPath $Zip)) { Log "No existe el .zip indicado: $Zip"; exit 2 }
    $zipItem = Get-Item -LiteralPath $Zip
} else {
    if (-not (Test-Path $ZipDir)) { Log "No existe $ZipDir. Primero use 'Copiar archivo' para dejar el .zip."; exit 2 }
    $zipItem = Get-ChildItem -Path $ZipDir -Recurse -Filter *.zip -ErrorAction SilentlyContinue | Where-Object { $_.FullName -notmatch '\\_extract\\' -and $_.FullName -notmatch '\\_backup\\' } | Sort-Object LastWriteTime -Descending | Select-Object -First 1
}
if (-not $zipItem) { Log "No se encontro ningun .zip en $ZipDir. Copie primero los componentes."; exit 2 }
Log ("ZIP: {0} ({1:N1} MB, {2})" -f $zipItem.FullName, ($zipItem.Length / 1MB), $zipItem.LastWriteTime)

# ---------- 2. descomprimir (.zip con .NET; .7z/.rar con 7-Zip si está instalado) ----------
$Extract = Join-Path $ZipDir ('_extract\' + (Get-Date -Format 'yyyyMMdd_HHmmss'))
$ext = ([IO.Path]::GetExtension($zipItem.Name)).ToLower()
$sevenZip = $null
foreach ($cand in @((Join-Path $env:ProgramFiles '7-Zip\7z.exe'), (Join-Path ${env:ProgramFiles(x86)} '7-Zip\7z.exe'))) {
    if ($cand -and (Test-Path $cand)) { $sevenZip = $cand; break }
}
if (-not $sevenZip) { $gc = Get-Command 7z.exe -ErrorAction SilentlyContinue; if ($gc) { $sevenZip = $gc.Source } }
try {
    New-Item -ItemType Directory -Path $Extract -Force | Out-Null
    if ($sevenZip) {
        Log "Descomprimiendo con 7-Zip: $sevenZip"
        & $sevenZip x -y ('-o' + $Extract) $zipItem.FullName | Out-Null
        if ($LASTEXITCODE -gt 1) { throw "7-Zip devolvio el codigo $LASTEXITCODE" }   # 0 = OK, 1 = avisos
    } elseif ($ext -eq '.zip') {
        try { Add-Type -AssemblyName System.IO.Compression.FileSystem -ErrorAction Stop; [System.IO.Compression.ZipFile]::ExtractToDirectory($zipItem.FullName, $Extract) }
        catch {
            # Respaldo para versiones de Windows sin .NET 4.5: Shell.Application
            $sh = New-Object -ComObject Shell.Application
            $sh.NameSpace($Extract).CopyHere($sh.NameSpace($zipItem.FullName).Items(), 0x14)
            Start-Sleep 2
        }
    } else {
        Log ("El archivo es '{0}' y en esta tienda no hay 7-Zip para descomprimirlo. Comprima los componentes en .zip o instale 7-Zip." -f $ext)
        exit 1
    }
    Log "Descomprimido en: $Extract"
} catch { Log "ERROR al descomprimir: $(Msg $_)"; exit 1 }

# Origen a fusionar: si el zip trae una sola carpeta raíz, se usa esa
$hijos = @(Get-ChildItem -LiteralPath $Extract -Force)
if ($hijos.Count -eq 1 -and $hijos[0].PSIsContainer) { $Origen = $hijos[0].FullName } else { $Origen = $Extract }
Log "Origen a copiar: $Origen"
# Diagnóstico: qué hay en la raíz del paquete (ayuda a ver si trae una carpeta de más)
$raizItems = @(Get-ChildItem -LiteralPath $Origen -Force)
$carp = @($raizItems | Where-Object { $_.PSIsContainer }).Count
$arch = @($raizItems | Where-Object { -not $_.PSIsContainer }).Count
Log ("Contenido en la raiz del paquete: {0} carpeta(s), {1} archivo(s) -> {2}" -f $carp, $arch, (($raizItems | Select-Object -First 12 | ForEach-Object { $_.Name }) -join ', '))

# Si el paquete envuelve todo en una carpeta con el mismo nombre del destino (PixelPOS = D:\PixelPos),
# se sube su contenido un nivel para que se fusione en la RAIZ de D:\PixelPos (y no en D:\PixelPos\PixelPOS).
$leaf = Split-Path $Destino -Leaf
$wrap = @(Get-ChildItem -LiteralPath $Origen -Force | Where-Object { $_.PSIsContainer -and $_.Name -ieq $leaf }) | Select-Object -First 1
if ($wrap) {
    Log ("El paquete trae la carpeta '{0}' (= destino): se fusiona su contenido en la raiz de {1}." -f $wrap.Name, $Destino)
    foreach ($item in @(Get-ChildItem -LiteralPath $wrap.FullName -Force)) {
        $target = Join-Path $Origen $item.Name
        if (Test-Path -LiteralPath $target) {
            # colision con un hermano del mismo nombre: fusionar en vez de fallar
            if ($item.PSIsContainer) { & robocopy.exe $item.FullName $target /E /MOVE /NFL /NDL /NP /R:2 /W:3 | Out-Null }
            else { Move-Item -LiteralPath $item.FullName -Destination $target -Force }
        } else {
            Move-Item -LiteralPath $item.FullName -Destination $Origen -Force
        }
    }
    Remove-Item -LiteralPath $wrap.FullName -Recurse -Force -ErrorAction SilentlyContinue
    $raizItems = @(Get-ChildItem -LiteralPath $Origen -Force)
    Log ("Tras reorganizar, se fusionara: {0}" -f (($raizItems | Select-Object -First 15 | ForEach-Object { $_.Name }) -join ', '))
}

# ---------- 3. detener servicios y aplicaciones ----------
Detener-Todo

# ---------- 4. RESPALDO (con todo cerrado) ----------
if (-not (Test-Path $Destino)) { New-Item -ItemType Directory -Path $Destino -Force | Out-Null }
$BkId  = Get-Date -Format 'yyyyMMdd_HHmmss'
$Bdir  = Join-Path $BackupRoot $BkId
$BkRep = Join-Path $Bdir 'reemplazados'
$BkAdd = Join-Path $Bdir 'agregados.txt'
$reemplazados = 0; $agregados = 0
try {
    New-Item -ItemType Directory -Path $Bdir -Force | Out-Null
    Log "---------- Respaldo previo en $Bdir ----------"
    $origLen = $Origen.TrimEnd('\').Length
    $nuevosRel = New-Object System.Collections.ArrayList
    $repRel    = New-Object System.Collections.ArrayList
    foreach ($f in @(Get-ChildItem -LiteralPath $Origen -Recurse -Force -ErrorAction SilentlyContinue)) {
        if ($f.PSIsContainer) { continue }
        $rel  = $f.FullName.Substring($origLen).TrimStart('\')
        $dest = Join-Path $Destino $rel
        if (Test-Path -LiteralPath $dest) {
            $bt = Join-Path $BkRep $rel
            $btDir = Split-Path $bt -Parent
            if (-not (Test-Path -LiteralPath $btDir)) { New-Item -ItemType Directory -Path $btDir -Force | Out-Null }
            try { Copy-Item -LiteralPath $dest -Destination $bt -Force -ErrorAction Stop; $reemplazados++; [void]$repRel.Add($rel) }
            catch { Log ("Aviso: no se pudo respaldar {0}: {1}" -f $dest, (Msg $_)) }
        } else {
            [void]$nuevosRel.Add($rel); $agregados++
        }
    }
    # listas completas de detalle, guardadas en la carpeta de respaldo de la tienda
    Set-Content -LiteralPath (Join-Path $Bdir 'reemplazados.txt') -Value @($repRel)    -Encoding UTF8
    Set-Content -LiteralPath $BkAdd                               -Value @($nuevosRel) -Encoding UTF8
    $manifest = @(
        "Fecha      : $(Get-Date -Format 'yyyy-MM-dd HH:mm:ss')",
        "Equipo     : $env:COMPUTERNAME",
        "ZIP        : $($zipItem.FullName)",
        "Destino    : $Destino",
        "Reemplazados: $reemplazados",
        "Agregados   : $agregados"
    )
    Set-Content -LiteralPath (Join-Path $Bdir 'manifest.txt') -Value $manifest -Encoding UTF8
    if (-not (Test-Path $BackupRoot)) { New-Item -ItemType Directory -Path $BackupRoot -Force | Out-Null }
    Set-Content -LiteralPath (Join-Path $BackupRoot '_ultimo.txt') -Value $BkId -Encoding UTF8
    Log ("Respaldo listo: {0} archivo(s) reemplazado(s) guardado(s), {1} nuevo(s) anotado(s)." -f $reemplazados, $agregados)
} catch {
    Log "ERROR al respaldar: $(Msg $_). Se cancela el despliegue para no dejar la tienda sin respaldo."
    Iniciar-Todo | Out-Null
    exit 1
}

# ---------- 5. fusionar en el destino (robocopy /E /IS, sin borrar lo demás) ----------
Log "---------- Copiando componentes a $Destino (reemplaza y agrega, no borra) ----------"
$rcLog = Join-Path $LogDir ('robocopy_{0}.log' -f (Get-Date -Format 'yyyyMMdd_HHmmss'))
$NoCopiados = 0
# /E subcarpetas incl. vacías | /IS copia aunque sean iguales | sin /PURGE ni /MIR = no borra nada existente
& robocopy.exe $Origen $Destino /E /IS /R:3 /W:5 /NP /NDL /NFL /LOG:$rcLog | Out-Null
$rc = $LASTEXITCODE
Log ("robocopy termino con codigo {0} ({1})." -f $rc, $(if ($rc -lt 8) { 'OK' } else { 'con errores' }))
if ($rc -ge 8) {
    $Errores++
    # extraer del log de robocopy los archivos que NO se pudieron copiar (suelen estar en uso)
    $fallidos = @()
    try {
        foreach ($ln in @(Get-Content -LiteralPath $rcLog -ErrorAction SilentlyContinue)) {
            if ($ln -match 'ERROR\s+\d+\s+\(0x[0-9A-Fa-f]+\)\s+Copying File\s+(.+?)\s*$') { $fallidos += $Matches[1].Trim() }
        }
    } catch {}
    $fallidos = @($fallidos | Select-Object -Unique)
    $NoCopiados = $fallidos.Count
    if ($NoCopiados -gt 0) {
        Set-Content -LiteralPath (Join-Path $Bdir 'no_copiados.txt') -Value $fallidos -Encoding UTF8
        $muestra = @($fallidos | Select-Object -First 15 | ForEach-Object { Split-Path $_ -Leaf })
        Log ("ATENCION: {0} archivo(s) NO se copiaron (en uso o sin permiso): {1}{2}" -f $NoCopiados, ($muestra -join ', '), $(if ($NoCopiados -gt $muestra.Count) { " ... y {0} mas" -f ($NoCopiados - $muestra.Count) } else { '' }))
        Log ("Lista completa en: {0}\no_copiados.txt. Suele ser una app abierta (impPixel) o el antivirus: cierrela y vuelva a desplegar." -f $Bdir)
    } else {
        Log "Revise $rcLog"
    }
}

# ---------- 6. reiniciar servicios ----------
Iniciar-Todo
$Fallos = Verificar

# limpieza de la carpeta temporal de extracción
try { Remove-Item -LiteralPath $Extract -Recurse -Force -ErrorAction SilentlyContinue } catch {}

$apps = Aviso-Reabrir
$camb = "{0} reemplazados, {1} agregados" -f $reemplazados, $agregados
Log "========================================"
Log "RESUMEN DE CAMBIOS EN $Destino"
Log ("CAMBIOS: reemplazados={0} agregados={1} nocopiados={2}" -f $reemplazados, $agregados, $NoCopiados)
Log ("Detalle de archivos: {0}\reemplazados.txt y agregados.txt{1}" -f $Bdir, $(if ($NoCopiados -gt 0) { ' (y no_copiados.txt)' } else { '' }))
Log "========================================"
Log "Log: $LogFile"
Log ("Respaldo para revertir: {0}" -f $Bdir)
if ($rc -ge 8)     { Log ("RESULTADO: {0} archivo(s) NO se copiaron (en uso en la tienda); el resto si ({1}). Cierre impPixel/otras apps y vuelva a desplegar. Reabrir en tienda: {2}" -f $NoCopiados, $camb, $apps); exit 1 }
if ($Fallos -gt 0) { Log ("RESULTADO: componentes copiados ({0}), pero {1} servicio(s) no quedaron en ejecucion. Reabrir en tienda: {2}" -f $camb, $Fallos, $apps); exit 1 }
if ($Errores -gt 0) { Log ("RESULTADO: despliegue completado con {0} aviso(s) ({1}). Reabrir en tienda: {2}" -f $Errores, $camb, $apps); exit 0 }
Log ("RESULTADO: COMPONENTES DESPLEGADOS Y SERVICIOS EN EJECUCION ({0}). Reabrir en tienda: {1}" -f $camb, $apps)
exit 0
