#requires -Version 5.1
<#
  EJECUTOR DE DESPLIEGUE EN TIENDAS
  Generado por la web "Despliegue en Tiendas". No contiene contraseñas:
  las credenciales se piden al iniciar y solo viven en memoria.

  Uso (desde la carpeta donde está este archivo y, si aplica, el .zip/.rar):
      powershell -ExecutionPolicy Bypass -File .\__NOMBRE_ARCHIVO__

  Genera en esta misma carpeta:
      estado.json                 progreso en vivo (la web lo puede leer)
      resultado_<id>.csv          informe final (abre en Excel)
      resultado_<id>.json         informe final (se puede cargar en la web)
#>
param(
    [switch]$SinConfirmar
)

$ErrorActionPreference = 'Stop'
$Here = Split-Path -Parent $MyInvocation.MyCommand.Path
if (-not $Here) { $Here = (Get-Location).Path }

# ---------------------------------------------------------------- configuración
$CfgB64 = '__CONFIG_B64__'
$Cfg = [Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($CfgB64)) | ConvertFrom-Json

$RunId  = (Get-Date).ToString('yyyyMMdd-HHmmss') + '-' + ([guid]::NewGuid().ToString('N').Substring(0, 4))
$Fecha  = (Get-Date).ToString('yyyy-MM-dd')
$Acciones = @{ script = 'Ejecutar script'; copiar = 'Copiar archivo'; depurar = 'Depurar D:\Despliegues' }

function Write-Titulo($t) { Write-Host ''; Write-Host ('=' * 78) -ForegroundColor DarkCyan; Write-Host "  $t" -ForegroundColor Cyan; Write-Host ('=' * 78) -ForegroundColor DarkCyan }

Write-Titulo 'DESPLIEGUE EN TIENDAS'
Write-Host ("  Acción     : {0}" -f $Acciones[$Cfg.accion])
Write-Host ("  Tiendas    : {0}" -f @($Cfg.tiendas).Count)
Write-Host ("  En paralelo: {0}" -f $Cfg.paralelo)
Write-Host ("  Generado   : {0}" -f $Cfg.generado)

# ---------------------------------------------------------------- preparación según acción
$Ctx = [hashtable]::Synchronized(@{})
$Ctx.Accion     = $Cfg.accion
$Ctx.RunId      = $RunId
$Ctx.Fecha      = $Fecha
$Ctx.Timeout    = [int]$Cfg.timeoutSeg
$Ctx.Metodo     = $Cfg.metodo
$Ctx.Conservar  = [bool]$Cfg.conservar
$Ctx.DepurarDias    = [int]$Cfg.depurar.dias
$Ctx.DepurarSimular = [bool]$Cfg.depurar.simular
$Ctx.DepurarAuto    = [bool]$Cfg.depurar.auto

if ($Cfg.accion -eq 'script') {
    $Ctx.ScriptNombre = $Cfg.script.nombre
    $Ctx.ScriptTipo   = $Cfg.script.tipo          # bat | ps1
    $Ctx.ScriptBytes  = [Convert]::FromBase64String($Cfg.script.b64)
    Write-Host ("  Script     : {0} ({1} bytes){2}" -f $Cfg.script.nombre, $Ctx.ScriptBytes.Length, $(if ($Cfg.script.origen -eq 'consola') { '  [escrito en la consola web]' } else { '' }))
    Write-Host ("  Método     : {0}" -f $(if ($Cfg.metodo -eq 'winrm') { 'WinRM (Invoke-Command)' } else { 'Servicio temporal por SMB' }))
    Write-Host ("  Tiempo máx.: {0} s por tienda" -f $Ctx.Timeout)
    if ($Cfg.script.origen -eq 'consola') {
        Write-Host '  Comando    :' -ForegroundColor Yellow
        [Text.Encoding]::UTF8.GetString($Ctx.ScriptBytes) -split "`r?`n" | Select-Object -First 15 | ForEach-Object { Write-Host "      $_" -ForegroundColor Yellow }
    }
}

if ($Cfg.accion -eq 'copiar') {
    $local = Join-Path $Here $Cfg.archivo.nombre
    if (-not (Test-Path -LiteralPath $local)) {
        Write-Host ''
        Write-Host ("  No se encontró '{0}' junto al ejecutor." -f $Cfg.archivo.nombre) -ForegroundColor Yellow
        $local = Read-Host '  Escriba la ruta completa del archivo a copiar'
        $local = $local.Trim('"', ' ')
        if (-not (Test-Path -LiteralPath $local)) { Write-Host '  Archivo no encontrado. Fin.' -ForegroundColor Red; Read-Host '  Enter para salir'; exit 1 }
    }
    $fi = Get-Item -LiteralPath $local
    if ([int64]$Cfg.archivo.tamano -gt 0 -and $fi.Length -ne [int64]$Cfg.archivo.tamano) {
        Write-Host ("  ATENCIÓN: el archivo mide {0:N0} bytes y en la web se eligió uno de {1:N0} bytes." -f $fi.Length, [int64]$Cfg.archivo.tamano) -ForegroundColor Yellow
        if ((Read-Host '  ¿Continuar con este archivo? (S/N)') -notmatch '^[sS]') { exit 1 }
    }
    $Ctx.Local      = $fi.FullName
    $Ctx.FileName   = $fi.Name
    $Ctx.FileSize   = [int64]$fi.Length
    $Ctx.Existe     = $Cfg.existe
    $Ctx.DestRel    = $(if ($Cfg.destino -eq 'raiz') { '' } else { '\Despliegues' })
    if ($Cfg.subcarpetaFecha) { $Ctx.DestRel = $Ctx.DestRel + '\' + $Fecha }
    $Ctx.Hash = $null
    if ($Cfg.verificarHash) {
        Write-Host '  Calculando hash SHA256 del archivo local...'
        $Ctx.Hash = (Get-FileHash -LiteralPath $fi.FullName -Algorithm SHA256).Hash
    }
    Write-Host ("  Archivo    : {0} ({1:N1} MB)" -f $fi.Name, ($fi.Length / 1MB))
    Write-Host ("  Destino    : D:{0}\{1}" -f $Ctx.DestRel, $fi.Name)
    Write-Host ("  Si existe  : {0}" -f $Cfg.existe)
    if ($Ctx.DepurarAuto) { Write-Host ("  Depuración : al terminar, borrar en D:\Despliegues lo que tenga más de {0} días" -f $Ctx.DepurarDias) }
}

if ($Cfg.accion -eq 'depurar') {
    Write-Host ("  Depurar    : D:\Despliegues, elementos con más de {0} días{1}" -f $Ctx.DepurarDias, $(if ($Ctx.DepurarSimular) { '  [SOLO SIMULACIÓN, no se borra nada]' } else { '' }))
}

# ---------------------------------------------------------------- credenciales
Write-Titulo 'CREDENCIALES'
Write-Host '  Se piden ahora y no se guardan en ningún archivo. Se prueban en orden.'
$Creds = New-Object System.Collections.ArrayList
$n = 0
foreach ($u in @($Cfg.usuarios)) {
    if (-not $u) { continue }
    $n++
    $c = $null
    try { $c = Get-Credential -UserName $u -Message ("Credencial {0} para las tiendas ({1})" -f $n, $u) } catch { $c = $null }
    if ($c) { [void]$Creds.Add($c) } else { Write-Host ("  Credencial {0} omitida." -f $n) -ForegroundColor Yellow }
}
if ($Creds.Count -eq 0) { Write-Host '  No se ingresó ninguna credencial. Fin.' -ForegroundColor Red; Read-Host '  Enter para salir'; exit 1 }
$Ctx.Creds = $Creds.ToArray()

if (-not $SinConfirmar) {
    Write-Host ''
    $r = Read-Host ("  Se procesarán {0} tiendas. Escriba SI para continuar" -f @($Cfg.tiendas).Count)
    if ($r -ne 'SI' -and $r -ne 'si' -and $r -ne 'Si') { Write-Host '  Cancelado.'; exit 0 }
}

# ---------------------------------------------------------------- utilidades nativas (espacio libre en disco remoto)
if (-not ('DT.Native' -as [type])) {
    Add-Type -Namespace DT -Name Native -MemberDefinition @'
[DllImport("kernel32.dll", SetLastError = true, CharSet = CharSet.Unicode)]
public static extern bool GetDiskFreeSpaceEx(string lpDirectoryName, out ulong lpFreeBytesAvailable, out ulong lpTotalNumberOfBytes, out ulong lpTotalNumberOfFreeBytes);
'@
}

# ---------------------------------------------------------------- estado compartido
$Items = New-Object System.Collections.ArrayList
foreach ($t in @($Cfg.tiendas)) {
    $h = [hashtable]::Synchronized(@{})
    $h.marca = $t.marca; $h.codigo = $t.codigo; $h.tienda = $t.tienda; $h.ip = $t.ip; $h.sistema = $t.sistema
    $h.estado = 'Pendiente'; $h.detalle = ''; $h.credencial = ''; $h.progreso = 0
    $h.inicio = ''; $h.fin = ''; $h.salida = ''; $h.final = $false
    [void]$Items.Add($h)
}

# ---------------------------------------------------------------- trabajo por tienda (corre en paralelo)
$Worker = {
    param($it, $ctx)

    function St($e, $d) { $it.estado = $e; if ($null -ne $d) { $it.detalle = [string]$d } }
    function Fin($e, $d) { St $e $d; $it.fin = (Get-Date).ToString('s'); $it.progreso = 100; $it.final = $true }

    function Test-Port($ip, $port, $ms) {
        $c = New-Object Net.Sockets.TcpClient
        try {
            $ar = $c.BeginConnect($ip, $port, $null, $null)
            if (-not $ar.AsyncWaitHandle.WaitOne($ms, $false)) { return $false }
            $c.EndConnect($ar); return $true
        } catch { return $false } finally { $c.Close() }
    }

    function Get-Win32Code($err) {
        $e = $err.Exception
        while ($e) {
            if ($e -is [ComponentModel.Win32Exception]) { return $e.NativeErrorCode }
            if ($e.PSObject.Properties['NativeErrorCode']) { return $e.NativeErrorCode }
            $e = $e.InnerException
        }
        return 0
    }

    function Bytes-Text($b) {
        try { $enc = [Text.Encoding]::GetEncoding([Globalization.CultureInfo]::CurrentCulture.TextInfo.OEMCodePage) } catch { $enc = [Text.Encoding]::Default }
        if ($b.Length -ge 3 -and $b[0] -eq 0xEF -and $b[1] -eq 0xBB -and $b[2] -eq 0xBF) { return [Text.Encoding]::UTF8.GetString($b, 3, $b.Length - 3) }
        if ($b.Length -ge 2 -and $b[0] -eq 0xFF -and $b[1] -eq 0xFE) { return [Text.Encoding]::Unicode.GetString($b, 2, $b.Length - 2) }
        return $enc.GetString($b)
    }

    function Fmt-MB($b) { '{0:N1} MB' -f ($b / 1MB) }

    function Invoke-Depurar($unc, $dias, $simular) {
        $base = "$unc\Despliegues"
        if (-not (Test-Path -LiteralPath $base)) { return @{ ok = $true; texto = 'No existe D:\Despliegues: nada que depurar' } }
        $corte = (Get-Date).Date.AddDays(-$dias)
        $lista = @()
        foreach ($x in @(Get-ChildItem -LiteralPath $base -Force)) {
            $f = $x.LastWriteTime
            $d = [datetime]::MinValue
            if ($x.PSIsContainer -and [datetime]::TryParseExact($x.Name, 'yyyy-MM-dd', $null, [Globalization.DateTimeStyles]::None, [ref]$d)) { $f = $d }
            if ($x.Name -eq '_scripts') {
                # carpeta de trabajo: se depuran sus subcarpetas viejas, no la carpeta en sí
                foreach ($s in @(Get-ChildItem -LiteralPath $x.FullName -Force)) { if ($s.LastWriteTime -lt $corte) { $lista += $s } }
                continue
            }
            if ($f -lt $corte) { $lista += $x }
        }
        if ($lista.Count -eq 0) { return @{ ok = $true; texto = "Nada con más de $dias días en D:\Despliegues" } }
        $total = [int64]0
        foreach ($x in $lista) {
            if ($x.PSIsContainer) { $total += [int64](@(Get-ChildItem -LiteralPath $x.FullName -Recurse -Force -File -ErrorAction SilentlyContinue) | Measure-Object Length -Sum).Sum }
            else { $total += $x.Length }
        }
        $nombres = ($lista | Select-Object -First 6 | ForEach-Object { $_.Name }) -join ', '
        if ($lista.Count -gt 6) { $nombres += ', …' }
        if ($simular) { return @{ ok = $true; texto = ("SIMULACIÓN: se borrarían {0} elementos ({1}): {2}" -f $lista.Count, (Fmt-MB $total), $nombres) } }
        $fallos = 0
        foreach ($x in $lista) { try { Remove-Item -LiteralPath $x.FullName -Recurse -Force -ErrorAction Stop } catch { $fallos++ } }
        $txt = "Depurados {0} elementos ({1}): {2}" -f ($lista.Count - $fallos), (Fmt-MB $total), $nombres
        if ($fallos) { $txt += " | $fallos no se pudieron borrar (en uso o sin permiso)" }
        return @{ ok = ($fallos -eq 0); texto = $txt }
    }

    $it.inicio = (Get-Date).ToString('s')
    $ip = $it.ip
    $unc = "\\$ip\D$"
    $drv = $null
    try {
        # 1) conectividad
        St 'Conectando' 'Comprobando puerto 445 (SMB)'
        if (-not (Test-Port $ip 445 2500)) {
            if (Test-Connection -ComputerName $ip -Count 1 -Quiet -ErrorAction SilentlyContinue) { Fin 'Sin conexión' 'Responde ping pero el puerto 445 (SMB) está cerrado' }
            else { Fin 'Sin conexión' 'No responde (apagado, sin red o IP incorrecta)' }
            return
        }

        # 2) credenciales: se prueban en orden contra \\IP\D$
        St 'Conectando' 'Validando credenciales'
        $codes = @(); $msgs = @()
        for ($i = 0; $i -lt $ctx.Creds.Count; $i++) {
            $c = $ctx.Creds[$i]
            $u = $c.UserName
            if ($u.StartsWith('.\')) { $u = "$ip\" + $u.Substring(2) } elseif ($u -notmatch '\\|@') { $u = "$ip\$u" }
            $pc = New-Object System.Management.Automation.PSCredential($u, $c.Password)
            $name = 'DT' + [guid]::NewGuid().ToString('N').Substring(0, 10)
            try {
                $drv = New-PSDrive -Name $name -PSProvider FileSystem -Root $unc -Credential $pc -Scope Script -ErrorAction Stop
                $it.credencial = "Credencial $($i + 1)"
                break
            } catch {
                $codes += (Get-Win32Code $_); $msgs += $_.Exception.Message
                $drv = $null
            }
        }
        if (-not $drv) {
            $authCodes = @(5, 86, 1326, 1327, 1328, 1329, 1330, 1331, 1385, 1909)
            if ($codes -contains 67) { Fin 'Falló' 'No existe el disco D: o el recurso D$ no está compartido'; return }
            if ($codes -contains 1219) { Fin 'Falló' 'Ya hay una conexión a esta IP con otro usuario en este PC (net use). Ciérrela y reintente.'; return }
            if ($codes -contains 53 -or $codes -contains 64 -or $codes -contains 1231) { Fin 'Sin conexión' ('Ruta de red no accesible: ' + $msgs[-1]); return }
            $todasAuth = $true; foreach ($k in $codes) { if ($authCodes -notcontains $k) { $todasAuth = $false } }
            if ($todasAuth) { Fin 'Credenciales inválidas' ('Ninguna credencial fue aceptada: ' + $msgs[-1]); return }
            Fin 'Falló' ('No se pudo conectar a D$: ' + $msgs[-1]); return
        }

        # 3) acción
        switch ($ctx.Accion) {

            'copiar' {
                $destDir = $unc + $ctx.DestRel
                $destLocal = 'D:' + $ctx.DestRel + '\' + $ctx.FileName
                $dest = Join-Path $destDir $ctx.FileName
                if (-not (Test-Path -LiteralPath $destDir)) { New-Item -ItemType Directory -Path $destDir -Force | Out-Null }
                if ((Test-Path -LiteralPath $dest) -and $ctx.Existe -eq 'omitir') {
                    $txt = "Ya existe $destLocal (omitido)"
                    if ($ctx.DepurarAuto) { $r = Invoke-Depurar $unc $ctx.DepurarDias $false; $txt += ' | ' + $r.texto }
                    Fin 'Omitido' $txt; return
                }
                $free = [uint64]0; $tot = [uint64]0; $tf = [uint64]0
                if ([DT.Native]::GetDiskFreeSpaceEx($destDir + '\', [ref]$free, [ref]$tot, [ref]$tf)) {
                    if ($free -lt [uint64]($ctx.FileSize + 50MB)) { Fin 'Falló' ("Espacio insuficiente en D: (libre {0}, requiere {1})" -f (Fmt-MB $free), (Fmt-MB $ctx.FileSize)); return }
                }
                $tmp = $dest + '.part'
                St 'Copiando' ("Copiando a $destLocal")
                $src = $null; $dst = $null
                try {
                    $src = [IO.File]::Open($ctx.Local, 'Open', 'Read', 'Read')
                    $dst = [IO.File]::Open($tmp, 'Create', 'Write', 'None')
                    $buf = New-Object byte[] (4MB)
                    $done = [int64]0
                    while (($n = $src.Read($buf, 0, $buf.Length)) -gt 0) {
                        $dst.Write($buf, 0, $n); $done += $n
                        if ($ctx.FileSize -gt 0) { $it.progreso = [int](100 * $done / $ctx.FileSize) }
                        $it.detalle = ("Copiando {0}% ({1} de {2})" -f $it.progreso, (Fmt-MB $done), (Fmt-MB $ctx.FileSize))
                    }
                } finally { if ($src) { $src.Close() }; if ($dst) { $dst.Close() } }
                $len = (Get-Item -LiteralPath $tmp).Length
                if ($len -ne $ctx.FileSize) { Remove-Item -LiteralPath $tmp -Force -ErrorAction SilentlyContinue; Fin 'Falló' "Archivo incompleto ($len de $($ctx.FileSize) bytes)"; return }
                if ($ctx.Hash) {
                    St 'Copiando' 'Verificando hash SHA256'
                    $hr = (Get-FileHash -LiteralPath $tmp -Algorithm SHA256).Hash
                    if ($hr -ne $ctx.Hash) { Remove-Item -LiteralPath $tmp -Force -ErrorAction SilentlyContinue; Fin 'Falló' 'El hash no coincide: copia corrupta'; return }
                }
                if (Test-Path -LiteralPath $dest) { Remove-Item -LiteralPath $dest -Force }
                Rename-Item -LiteralPath $tmp -NewName $ctx.FileName
                $txt = "Copiado en $destLocal ($(Fmt-MB $ctx.FileSize))" + $(if ($ctx.Hash) { ', hash OK' } else { '' })
                $estado = 'Completado'
                if ($ctx.DepurarAuto) {
                    St 'Depurando' $txt
                    $r = Invoke-Depurar $unc $ctx.DepurarDias $false
                    $txt += ' | ' + $r.texto
                }
                Fin $estado $txt
            }

            'depurar' {
                St 'Depurando' 'Revisando D:\Despliegues'
                $r = Invoke-Depurar $unc $ctx.DepurarDias $ctx.DepurarSimular
                if ($r.ok) { Fin 'Completado' $r.texto } else { Fin 'Falló' $r.texto }
            }

            'script' {
                $rel = '\Despliegues\_scripts\' + $ctx.RunId
                $stage = $unc + $rel
                $stageLocal = 'D:' + $rel
                New-Item -ItemType Directory -Path $stage -Force | Out-Null
                [IO.File]::WriteAllBytes((Join-Path $stage $ctx.ScriptNombre), $ctx.ScriptBytes)
                if ($ctx.ScriptTipo -eq 'ps1') {
                    $linea = 'powershell.exe -NoProfile -NonInteractive -ExecutionPolicy Bypass -File "' + $ctx.ScriptNombre + '" > "salida.log" 2>&1'
                } else {
                    $linea = 'cmd.exe /c "' + $ctx.ScriptNombre + '" > "salida.log" 2>&1'
                }
                $run = @(
                    '@echo off',
                    ('cd /d "' + $stageLocal + '"'),
                    $linea,
                    '>"exitcode.tmp" echo %ERRORLEVEL%',
                    'move /y "exitcode.tmp" "exitcode.txt" >nul'
                ) -join "`r`n"
                [IO.File]::WriteAllText((Join-Path $stage 'run.cmd'), $run + "`r`n", [Text.Encoding]::ASCII)
                $runLocal = $stageLocal + '\run.cmd'

                St 'Ejecutando' ("Ejecutando $($ctx.ScriptNombre)")
                $svc = $null; $job = $null
                if ($ctx.Metodo -eq 'winrm') {
                    if (-not (Test-Port $ip 5985 2500)) { Fin 'Sin conexión' 'Puerto 5985 (WinRM) cerrado. Use el método "Servicio temporal por SMB".'; return }
                    $c = $ctx.Creds[[int]($it.credencial -replace '\D', '') - 1]
                    $u = $c.UserName
                    if ($u.StartsWith('.\')) { $u = "$ip\" + $u.Substring(2) } elseif ($u -notmatch '\\|@') { $u = "$ip\$u" }
                    $pc = New-Object System.Management.Automation.PSCredential($u, $c.Password)
                    try {
                        $job = Invoke-Command -ComputerName $ip -Credential $pc -ScriptBlock { param($p) & cmd.exe /c $p } -ArgumentList $runLocal -AsJob -ErrorAction Stop
                    } catch { Fin 'Falló' ('WinRM: ' + $_.Exception.Message); return }
                } else {
                    $svc = 'DespliegueTmp_' + ($ctx.RunId -replace '\W', '') + '_' + ($ip -replace '\.', '')
                    $bin = 'cmd.exe /c start /b cmd.exe /c ' + $runLocal
                    $o = & sc.exe "\\$ip" create $svc binPath= $bin start= demand 2>&1
                    if ($LASTEXITCODE -ne 0) { Fin 'Falló' ('No se pudo crear el servicio temporal: ' + (($o | Out-String).Trim() -replace '\s+', ' ')); return }
                    $null = & sc.exe "\\$ip" start $svc 2>&1   # cmd no es un servicio real: el error 1053 es esperado
                }

                $exitFile = Join-Path $stage 'exitcode.txt'
                $limite = (Get-Date).AddSeconds($ctx.Timeout)
                $seg = 0
                while (-not (Test-Path -LiteralPath $exitFile) -and (Get-Date) -lt $limite) {
                    Start-Sleep -Seconds 2; $seg += 2
                    $it.detalle = "Ejecutando $($ctx.ScriptNombre) ($seg s)"
                    if ($job -and $job.State -eq 'Failed') { break }
                }
                if ($svc) { $null = & sc.exe "\\$ip" delete $svc 2>&1 }
                $salida = ''
                $log = Join-Path $stage 'salida.log'
                if (Test-Path -LiteralPath $log) { $salida = Bytes-Text ([IO.File]::ReadAllBytes($log)) }
                if ($job) {
                    if ($job.State -eq 'Failed') { $salida += "`r`n[WinRM] " + ($job.ChildJobs[0].JobStateInfo.Reason.Message) }
                    Stop-Job $job -ErrorAction SilentlyContinue; Remove-Job $job -Force -ErrorAction SilentlyContinue
                }
                if ($salida.Length -gt 20000) { $salida = $salida.Substring(0, 20000) + "`r`n[... salida recortada ...]" }
                $it.salida = $salida
                $ultimas = (($salida -split "`r?`n") | Where-Object { $_.Trim() } | Select-Object -Last 3) -join ' | '

                if (-not (Test-Path -LiteralPath $exitFile)) {
                    Fin 'Falló' ("Tiempo agotado ({0} s) o no se pudo iniciar. {1}" -f $ctx.Timeout, $ultimas)
                } else {
                    $code = [int](([IO.File]::ReadAllText($exitFile)).Trim())
                    if (-not $ctx.Conservar) { Remove-Item -LiteralPath $stage -Recurse -Force -ErrorAction SilentlyContinue }
                    $txt = "Código $code" + $(if ($ultimas) { ": $ultimas" } else { '' })
                    if ($code -eq 0) { Fin 'Completado' $txt }
                    elseif ($code -eq 2) { Fin 'No aplica' $txt }
                    else { Fin 'Falló' $txt }
                }
            }
        }
    } catch {
        Fin 'Falló' ('Error: ' + $_.Exception.Message)
    } finally {
        if ($drv) { Remove-PSDrive -Name $drv.Name -Scope Script -Force -ErrorAction SilentlyContinue }
        if (-not $it.final) { Fin 'Falló' 'Terminó sin resultado' }
    }
}

# ---------------------------------------------------------------- ejecución
Write-Titulo ("EJECUCIÓN  (id {0})" -f $RunId)
$EstadoPath = Join-Path $Here 'estado.json'
$Inicio = Get-Date

function Save-Estado([bool]$terminado) {
    $snap = @()
    foreach ($h in $Items) { $snap += New-Object psobject -Property ([ordered]@{
        marca = $h.marca; codigo = $h.codigo; tienda = $h.tienda; ip = $h.ip; sistema = $h.sistema
        estado = $h.estado; detalle = $h.detalle; credencial = $h.credencial; progreso = $h.progreso
        inicio = $h.inicio; fin = $h.fin; salida = $h.salida }) }
    $meta = [ordered]@{
        runId = $RunId; accion = $Cfg.accion; accionTexto = $Acciones[$Cfg.accion]
        inicio = $Inicio.ToString('s'); actualizado = (Get-Date).ToString('s'); terminado = $terminado
        total = $Items.Count; equipo = $env:COMPUTERNAME
    }
    $json = ConvertTo-Json -Depth 4 -InputObject ([ordered]@{ meta = $meta; items = $snap })
    try { [IO.File]::WriteAllText($EstadoPath, $json, (New-Object Text.UTF8Encoding $false)) } catch {}
    return $json
}

$Pool = [runspacefactory]::CreateRunspacePool(1, [Math]::Max(1, [int]$Cfg.paralelo))
$Pool.Open()
$Jobs = @()
foreach ($it in $Items) {
    $ps = [powershell]::Create()
    $ps.RunspacePool = $Pool
    [void]$ps.AddScript($Worker).AddArgument($it).AddArgument($Ctx)
    $Jobs += @{ ps = $ps; handle = $ps.BeginInvoke(); it = $it; mostrado = $false }
}

$colores = @{ 'Completado' = 'Green'; 'Omitido' = 'DarkYellow'; 'No aplica' = 'DarkYellow'; 'Falló' = 'Red'; 'Sin conexión' = 'Magenta'; 'Credenciales inválidas' = 'Magenta' }
$hechos = 0
while ($true) {
    foreach ($j in $Jobs) {
        if (-not $j.mostrado -and $j.handle.IsCompleted) {
            try { [void]$j.ps.EndInvoke($j.handle) } catch { if (-not $j.it.final) { $j.it.estado = 'Falló'; $j.it.detalle = $_.Exception.Message; $j.it.final = $true } }
            $j.ps.Dispose(); $j.mostrado = $true; $hechos++
            $c = $colores[$j.it.estado]; if (-not $c) { $c = 'Gray' }
            Write-Host ("[{0,3}/{1}] {2,-36} {3,-15} " -f $hechos, $Jobs.Count, ($j.it.tienda -replace '^(.{36}).*', '$1'), $j.it.ip) -NoNewline
            Write-Host ("{0,-22}" -f $j.it.estado) -ForegroundColor $c -NoNewline
            Write-Host (" {0}" -f $j.it.detalle) -ForegroundColor DarkGray
        }
    }
    $activos = @($Items | Where-Object { -not $_.final -and $_.estado -ne 'Pendiente' })
    $pct = [int](100 * $hechos / [Math]::Max(1, $Jobs.Count))
    $msg = ($activos | Select-Object -First 3 | ForEach-Object { "$($_.codigo): $($_.estado) $($_.progreso)%" }) -join '  '
    Write-Progress -Activity ("Despliegue: {0}/{1} terminadas" -f $hechos, $Jobs.Count) -Status ("{0}%  {1}" -f $pct, $msg) -PercentComplete $pct
    [void](Save-Estado $false)
    if ($hechos -ge $Jobs.Count) { break }
    Start-Sleep -Milliseconds 1000
}
Write-Progress -Activity 'Despliegue' -Completed
$Pool.Close(); $Pool.Dispose()

# ---------------------------------------------------------------- informe
$json = Save-Estado $true
[IO.File]::WriteAllText((Join-Path $Here "resultado_$RunId.json"), $json, (New-Object Text.UTF8Encoding $false))
$csv = Join-Path $Here "resultado_$RunId.csv"
$Items | ForEach-Object { New-Object psobject -Property ([ordered]@{
    Marca = $_.marca; Codigo = $_.codigo; Tienda = $_.tienda; IP = $_.ip; Sistema = $_.sistema
    Estado = $_.estado; Credencial = $_.credencial; Detalle = $_.detalle; Inicio = $_.inicio; Fin = $_.fin }) } |
    Export-Csv -LiteralPath $csv -NoTypeInformation -Delimiter ';' -Encoding UTF8

Write-Titulo 'RESUMEN'
$Items | Group-Object { $_.estado } | Sort-Object Count -Descending | ForEach-Object {
    $c = $colores[$_.Name]; if (-not $c) { $c = 'Gray' }
    Write-Host ("  {0,-24} {1,4}" -f $_.Name, $_.Count) -ForegroundColor $c
}
Write-Host ''
Write-Host ("  Duración : {0:mm\:ss}" -f ((Get-Date) - $Inicio))
Write-Host ("  Informe  : {0}" -f $csv)
Write-Host ("  Web      : cargue resultado_{0}.json o vigile esta carpeta" -f $RunId)
Write-Host ''
Read-Host '  Enter para cerrar'
