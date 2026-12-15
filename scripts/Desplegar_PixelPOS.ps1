# ==========================================================
#  Despliegue de componentes PixelPOS (para el agente, método Tarea programada)
#  Pasos:
#   1. Busca el .zip más reciente en D:\Despliegues (lo deja ahí la acción "Copiar archivo").
#   2. Lo descomprime en una carpeta temporal.
#   3. Detiene servicios y cierra las aplicaciones que bloquean los archivos.
#   4. FUSIONA el contenido en D:\PixelPos (robocopy /E):
#        - reemplaza los archivos y carpetas con el mismo nombre,
#        - agrega los nuevos,
#        - NO borra ni toca los demás archivos que ya existían.
#   5. Reinicia los servicios.
#  Todo se registra para trazabilidad. Corre como SYSTEM, sin ventana.
#  Códigos: 0 = OK | 1 = error | 2 = no se encontró .zip
# ==========================================================

# ---------------- CONFIGURACIÓN (ajuste si cambia algo) ----------------
$Destino     = 'D:\PixelPos'                                   # carpeta destino a fusionar
$ZipDir      = 'D:\Despliegues'                                # dónde buscar el .zip copiado
$ZipNombre   = ''                                              # nombre exacto del .zip; vacío = el más reciente
$Servicios   = @('APILocalService', 'ASSA_Comanda', 'ASSA_Sovos')   # servicios a detener/reiniciar
$DetenerSpooler = $true                                        # detener/reiniciar la cola de impresión
$Procesos    = @('ASSA_TPickUp', 'impPixel', 'Pixelpos', 'PixelBackUpSe', 'PixelRemote', 'SYSTEMSET', 'RepSrv')  # .exe a cerrar
$EsperaSeg   = 60                                              # espera máxima por servicio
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

function Detener([string]$n) {
    $svc = New-Object System.ServiceProcess.ServiceController($n)
    try { $svc.Refresh() } catch { Log "[$n] NO EXISTE (se omite)."; return $true }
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
    $svc = New-Object System.ServiceProcess.ServiceController($n)
    try { $svc.Refresh() } catch { return }
    if ($svc.Status -eq 'Running') { Log "[$n] Ya estaba EN EJECUCION."; return }
    Log "[$n] INICIANDO..."
    try { if ($svc.Status -ne 'StartPending') { $svc.Start() }; $svc.WaitForStatus('Running', $Espera); Log "[$n] INICIADO." }
    catch { Log "[$n] ERROR al iniciar: $(Msg $_)"; $script:Errores++ }
}

Log '==================== INICIO DESPLIEGUE ===================='
Log ("Equipo: {0} | Destino: {1}" -f $env:COMPUTERNAME, $Destino)

# ---------- 1. localizar el .zip ----------
if (-not (Test-Path $ZipDir)) { Log "No existe $ZipDir. Primero use 'Copiar archivo' para dejar el .zip."; exit 2 }
if ($ZipNombre) {
    $zip = Get-ChildItem -Path $ZipDir -Recurse -Filter $ZipNombre -ErrorAction SilentlyContinue | Select-Object -First 1
} else {
    $zip = Get-ChildItem -Path $ZipDir -Recurse -Filter *.zip -ErrorAction SilentlyContinue | Where-Object { $_.FullName -notmatch '\\_extract\\' } | Sort-Object LastWriteTime -Descending | Select-Object -First 1
}
if (-not $zip) { Log "No se encontró ningún .zip en $ZipDir. Copie primero los componentes."; exit 2 }
Log ("ZIP: {0} ({1:N1} MB, {2})" -f $zip.FullName, ($zip.Length / 1MB), $zip.LastWriteTime)

# ---------- 2. descomprimir ----------
$Extract = Join-Path $ZipDir ('_extract\' + (Get-Date -Format 'yyyyMMdd_HHmmss'))
try {
    New-Item -ItemType Directory -Path $Extract -Force | Out-Null
    $ok = $false
    try { Add-Type -AssemblyName System.IO.Compression.FileSystem -ErrorAction Stop; [System.IO.Compression.ZipFile]::ExtractToDirectory($zip.FullName, $Extract); $ok = $true }
    catch {
        # Respaldo para versiones de Windows sin .NET 4.5: Shell.Application
        $sh = New-Object -ComObject Shell.Application
        $sh.NameSpace($Extract).CopyHere($sh.NameSpace($zip.FullName).Items(), 0x14)
        Start-Sleep 2; $ok = $true
    }
    Log "Descomprimido en: $Extract"
} catch { Log "ERROR al descomprimir: $(Msg $_)"; exit 1 }

# Origen a fusionar: si el zip trae una sola carpeta raíz, se usa esa
$hijos = @(Get-ChildItem -LiteralPath $Extract -Force)
if ($hijos.Count -eq 1 -and $hijos[0].PSIsContainer) { $Origen = $hijos[0].FullName } else { $Origen = $Extract }
Log "Origen a copiar: $Origen"

# ---------- 3. detener servicios y aplicaciones ----------
Log '---------- Deteniendo servicios ----------'
$svcList = @($Servicios)
if ($DetenerSpooler) { $svcList += 'spooler' }
foreach ($n in $svcList) { if (-not (Detener $n)) { $Errores++ } }

Log '---------- Cerrando aplicaciones ----------'
foreach ($p in $Procesos) {
    $procs = @(Get-Process -Name $p -ErrorAction SilentlyContinue)
    if ($procs.Count -eq 0) { Log "[$p] no estaba en ejecución."; continue }
    try { Stop-Process -Name $p -Force -ErrorAction Stop; Log "[$p] cerrado ($($procs.Count) proceso(s))." }
    catch { Log "[$p] ERROR al cerrar: $(Msg $_)"; $Errores++ }
}
Start-Sleep -Seconds 3   # dar tiempo a que se liberen los archivos

# ---------- 4. fusionar en el destino (robocopy /E, sin borrar lo demás) ----------
if (-not (Test-Path $Destino)) { New-Item -ItemType Directory -Path $Destino -Force | Out-Null }
Log "---------- Copiando componentes a $Destino (reemplaza y agrega, no borra) ----------"
$rcLog = Join-Path $LogDir ('robocopy_{0}.log' -f (Get-Date -Format 'yyyyMMdd_HHmmss'))
# /E subcarpetas incl. vacías | /IS copia aunque sean iguales | sin /PURGE ni /MIR = no borra nada existente
& robocopy.exe $Origen $Destino /E /IS /R:2 /W:3 /NP /NDL /NFL /LOG:$rcLog | Out-Null
$rc = $LASTEXITCODE
Log ("robocopy terminó con código {0} ({1})." -f $rc, $(if ($rc -lt 8) { 'OK' } else { 'con errores' }))
if ($rc -ge 8) { $Errores++; Log "Revise $rcLog" }

# ---------- 5. reiniciar servicios ----------
Log '---------- Reiniciando servicios ----------'
foreach ($n in $svcList) { Iniciar $n }

# ---------- verificación ----------
Start-Sleep -Seconds 4
$Fallos = 0
foreach ($n in $svcList) {
    $svc = New-Object System.ServiceProcess.ServiceController($n)
    try { $svc.Refresh() } catch { continue }
    if ($svc.Status -eq 'Running') { Log "[$n] OK - EN EJECUCION" } else { Log "[$n] FALLO - Estado: $($svc.Status)"; $Fallos++ }
}

# limpieza de la carpeta temporal de extracción
try { Remove-Item -LiteralPath $Extract -Recurse -Force -ErrorAction SilentlyContinue } catch {}

Log "Log: $LogFile"
if ($rc -ge 8)   { Log 'RESULTADO: ERROR al copiar los componentes.'; exit 1 }
if ($Fallos -gt 0) { Log "RESULTADO: componentes copiados, pero $Fallos servicio(s) no quedaron en ejecución."; exit 1 }
if ($Errores -gt 0) { Log "RESULTADO: despliegue completado con $Errores aviso(s)."; exit 0 }
Log 'RESULTADO: COMPONENTES DESPLEGADOS Y SERVICIOS EN EJECUCION.'
exit 0
