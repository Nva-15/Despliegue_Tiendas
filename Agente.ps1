#requires -Version 5.1
<#
  AGENTE LOCAL - DESPLIEGUE EN TIENDAS
  Se abre en el PC conectado a la red de tiendas (VPN) y recibe las órdenes de la web
  https://nva-15.github.io/Despliegue_Tiendas/ para ejecutarlas en las tiendas marcadas.

  Inicio:  doble clic en Iniciar-Agente.cmd
     o     powershell -ExecutionPolicy Bypass -File .\Agente.ps1
  Cambiar contraseñas guardadas:
           powershell -ExecutionPolicy Bypass -File .\Agente.ps1 -CambiarCredenciales

  Seguridad:
   - Solo escucha en este PC (http://localhost:8765), no es accesible desde la red.
   - Solo acepta órdenes de la web autorizada y con el código de vinculación.
   - Las contraseñas se guardan cifradas con Windows (DPAPI): solo su usuario en este PC puede leerlas.
#>
param(
    [switch]$CambiarCredenciales,
    [int]$Puerto = 8765,
    [switch]$SinActualizar
)

$ErrorActionPreference = 'Stop'
$Version = '2026.12.16.0004'
$Origenes = @('https://nva-15.github.io', 'null')     # 'null' = web abierta como archivo local (index.html)

$Base = $env:LOCALAPPDATA
if (-not $Base) { $Base = Join-Path $HOME '.local' }
$Dir = Join-Path $Base 'DespliegueTiendas'
$DirArch = Join-Path $Dir 'archivos'
$DirRes  = Join-Path $Dir 'resultados'
foreach ($d in @($Dir, $DirArch, $DirRes)) { if (-not (Test-Path $d)) { New-Item -ItemType Directory -Path $d -Force | Out-Null } }

function Write-Titulo($t) { Write-Host ''; Write-Host ('=' * 78) -ForegroundColor DarkCyan; Write-Host "  $t" -ForegroundColor Cyan; Write-Host ('=' * 78) -ForegroundColor DarkCyan }
try { $Host.UI.RawUI.WindowTitle = 'Agente Despliegue Tiendas' } catch {}

Write-Titulo "AGENTE DESPLIEGUE EN TIENDAS  v$Version"

# ---------------------------------------------------------------- actualización automática
# Descarga la última versión publicada; si es más nueva, reemplaza este archivo y se reinicia.
$UrlAgente = 'https://nva-15.github.io/Despliegue_Tiendas/Agente.ps1'
if (-not $SinActualizar -and $PSCommandPath) {
    try {
        Write-Host '  Buscando actualizaciones...' -ForegroundColor DarkGray
        [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor 3072   # TLS 1.2
        $rq = [Net.HttpWebRequest]::Create($UrlAgente + '?t=' + [DateTime]::Now.Ticks)
        $rq.Timeout = 8000; $rq.ReadWriteTimeout = 15000
        $rq.Proxy = [Net.WebRequest]::GetSystemWebProxy(); $rq.Proxy.Credentials = [Net.CredentialCache]::DefaultCredentials
        $rp = $rq.GetResponse()
        $ms = New-Object IO.MemoryStream
        try { $rp.GetResponseStream().CopyTo($ms) } finally { $rp.Close() }
        $nuevo = $ms.ToArray()
        $mv = [regex]::Match([Text.Encoding]::UTF8.GetString($nuevo), "Version = '([0-9.]+)'")
        if ($mv.Success -and [string]::CompareOrdinal($mv.Groups[1].Value, $Version) -gt 0) {
            Write-Host ("  Actualizando el agente: v{0} -> v{1}" -f $Version, $mv.Groups[1].Value) -ForegroundColor Green
            [IO.File]::WriteAllBytes($PSCommandPath, $nuevo)
            $arg = @{ SinActualizar = $true; Puerto = $Puerto }
            if ($CambiarCredenciales) { $arg.CambiarCredenciales = $true }
            & $PSCommandPath @arg
            exit $LASTEXITCODE
        }
        Write-Host '  El agente está actualizado.' -ForegroundColor DarkGray
    } catch {
        Write-Host ("  No se pudo comprobar actualizaciones ({0}). Se continúa con esta versión." -f $_.Exception.Message) -ForegroundColor DarkYellow
    }
}

# ---------------------------------------------------------------- código de vinculación
$CfgPath = Join-Path $Dir 'agente.json'
$Conf = $null
if (Test-Path $CfgPath) { try { $Conf = Get-Content $CfgPath -Raw | ConvertFrom-Json } catch { $Conf = $null } }
if (-not $Conf -or -not $Conf.token) {
    $rng = [Security.Cryptography.RandomNumberGenerator]::Create()
    $b = New-Object byte[] 6; $rng.GetBytes($b)
    $hex = ([BitConverter]::ToString($b) -replace '-', '').ToUpper()
    $Conf = [pscustomobject]@{ token = ($hex.Substring(0, 4) + '-' + $hex.Substring(4, 4) + '-' + $hex.Substring(8, 4)); usuarios = @('.\administrador', '.\caja') }
    $Conf | ConvertTo-Json | Set-Content -Path $CfgPath -Encoding UTF8
}
$Token = $Conf.token

# ---------------------------------------------------------------- credenciales (lista, cifradas con DPAPI)
# Cada credencial es un archivo Export-Clixml (usuario + contraseña cifrada para este usuario de Windows)
# en la carpeta 'cred', con nombre NN_etiqueta.xml. Se prueban en orden de nombre, de la 01 en adelante.
# Permite varias con el mismo usuario (p. ej. tiendas con distinta clave de administrador).
$DirCred = Join-Path $Dir 'cred'
if (-not (Test-Path $DirCred)) { New-Item -ItemType Directory -Path $DirCred -Force | Out-Null }

function Get-Creds {
    $lista = New-Object System.Collections.ArrayList
    foreach ($f in @(Get-ChildItem -LiteralPath $DirCred -Filter '*.xml' -ErrorAction SilentlyContinue | Sort-Object Name)) {
        try { [void]$lista.Add([pscustomobject]@{ archivo = $f.FullName; cred = (Import-Clixml $f.FullName) }) } catch {}
    }
    return $lista
}

function Add-Cred([string]$usuario, $password) {
    $existentes = @(Get-ChildItem -LiteralPath $DirCred -Filter '*.xml' -ErrorAction SilentlyContinue)
    $n = ($existentes.Count + 1).ToString('00')
    $etiqueta = ($usuario -replace '[^A-Za-z0-9]', '_')
    $cred = New-Object System.Management.Automation.PSCredential($usuario, $password)
    $cred | Export-Clixml -Path (Join-Path $DirCred "${n}_${etiqueta}.xml")
}

# Migración desde el formato anterior (credencial1.xml / credencial2.xml)
if (@(Get-ChildItem -LiteralPath $DirCred -Filter '*.xml' -ErrorAction SilentlyContinue).Count -eq 0) {
    $i = 0
    foreach ($u in @($Conf.usuarios)) {
        $i++; $viejo = Join-Path $Dir ("credencial$i.xml")
        if (Test-Path $viejo) { try { $c = Import-Clixml $viejo; Add-Cred $c.UserName $c.Password; Remove-Item $viejo -Force } catch {} }
    }
}

function Leer-Password([string]$msg) {
    $s = Read-Host -AsSecureString ('  ' + $msg)
    return $s
}

# Primera vez: pide administrador y caja
if (@(Get-Creds).Count -eq 0 -and -not $CambiarCredenciales) {
    Write-Titulo 'CONFIGURACIÓN DE CREDENCIALES (primera vez)'
    Write-Host '  Se guardan cifradas para su usuario de Windows. No se guardan en la web.' -ForegroundColor DarkGray
    foreach ($u in @('.\administrador', '.\caja')) {
        Write-Host ("  Contraseña de {0} (Enter para omitir):" -f $u) -ForegroundColor Yellow
        $pw = Leer-Password "$u : "
        if ($pw.Length -gt 0) { Add-Cred $u $pw; Write-Host '  Guardada.' -ForegroundColor DarkGray }
    }
}

# Menú para administrar la lista (Iniciar-Agente.cmd -CambiarCredenciales)
if ($CambiarCredenciales) {
    while ($true) {
        Write-Titulo 'CREDENCIALES GUARDADAS'
        $cs = Get-Creds
        if ($cs.Count -eq 0) { Write-Host '  (ninguna)' -ForegroundColor DarkGray }
        else { $k = 0; foreach ($c in $cs) { $k++; Write-Host ("   {0}. {1}" -f $k, $c.cred.UserName) } }
        Write-Host ''
        Write-Host '  [A] Agregar   [B] Borrar una   [T] Terminar y continuar' -ForegroundColor Cyan
        $op = (Read-Host '  Opción').Trim().ToUpper()
        if ($op -eq 'A') {
            $u = (Read-Host '  Usuario (Enter = .\administrador)').Trim()
            if (-not $u) { $u = '.\administrador' }
            $pw = Leer-Password "Contraseña de $u : "
            if ($pw.Length -gt 0) { Add-Cred $u $pw; Write-Host '  Agregada.' -ForegroundColor Green } else { Write-Host '  Sin contraseña: no se agregó.' -ForegroundColor DarkYellow }
        } elseif ($op -eq 'B') {
            $cs = Get-Creds
            $num = Read-Host '  Número a borrar'
            if ($num -match '^\d+$' -and [int]$num -ge 1 -and [int]$num -le $cs.Count) { Remove-Item -LiteralPath $cs[[int]$num - 1].archivo -Force; Write-Host '  Borrada.' -ForegroundColor Yellow }
        } elseif ($op -eq 'T') { break }
    }
}

$Creds = @(Get-Creds | ForEach-Object { $_.cred })
if ($Creds.Count -eq 0) {
    Write-Host '  No hay credenciales guardadas. Abra con  Iniciar-Agente.cmd -CambiarCredenciales  para agregarlas.' -ForegroundColor Red
    Read-Host '  Enter para salir'; exit 1
}

# ---------------------------------------------------------------- utilidades nativas
if (-not ('DT.Native' -as [type])) {
    Add-Type -Namespace DT -Name Native -MemberDefinition @'
[DllImport("kernel32.dll", SetLastError = true, CharSet = CharSet.Unicode)]
public static extern bool GetDiskFreeSpaceEx(string lpDirectoryName, out ulong lpFreeBytesAvailable, out ulong lpTotalNumberOfBytes, out ulong lpTotalNumberOfFreeBytes);
'@
}

# Trabajo por tienda (compartido por Agente.ps1 y el ejecutor .ps1). Se inserta en el build.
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

    # ---- Copia un archivo a la tienda. NO finaliza: devuelve @{ estado; txt; copied }. ----
    function Copy-UnArchivo($local, $fileName, $fileSize, $hash, $destRel, $baseDone, $grandTotal) {
        $destDir = $unc + $destRel
        $destLocal = 'D:' + $destRel + '\' + $fileName
        $dest = Join-Path $destDir $fileName
        if (-not (Test-Path -LiteralPath $destDir)) { New-Item -ItemType Directory -Path $destDir -Force | Out-Null }
        if ((Test-Path -LiteralPath $dest) -and $ctx.Existe -eq 'omitir') {
            return @{ estado = 'Omitido'; txt = "Ya existe $destLocal (omitido)"; copied = 0 }
        }
        $free = [uint64]0; $tot = [uint64]0; $tf = [uint64]0
        if ([DT.Native]::GetDiskFreeSpaceEx($destDir + '\', [ref]$free, [ref]$tot, [ref]$tf)) {
            if ($free -lt [uint64]($fileSize + 50MB)) { return @{ estado = 'Falló'; txt = ("Espacio insuficiente en D: (libre {0}, requiere {1})" -f (Fmt-MB $free), (Fmt-MB $fileSize)); copied = 0 } }
        }
        $tmp = $dest + '.part'
        St 'Copiando' ("Copiando a $destLocal")
        $src = $null; $dst = $null
        try {
            $src = [IO.File]::Open($local, 'Open', 'Read', 'Read')
            $dst = [IO.File]::Open($tmp, 'Create', 'Write', 'None')
            $buf = New-Object byte[] (4MB)
            $done = [int64]0
            while (($n = $src.Read($buf, 0, $buf.Length)) -gt 0) {
                $dst.Write($buf, 0, $n); $done += $n
                if ($grandTotal -gt 0) { $it.progreso = [int](100 * ($baseDone + $done) / $grandTotal) }
                $it.detalle = ("Copiando {0} {1}% ({2} de {3})" -f $fileName, $it.progreso, (Fmt-MB $done), (Fmt-MB $fileSize))
            }
        } finally { if ($src) { $src.Close() }; if ($dst) { $dst.Close() } }
        $len = (Get-Item -LiteralPath $tmp).Length
        if ($len -ne $fileSize) { Remove-Item -LiteralPath $tmp -Force -ErrorAction SilentlyContinue; return @{ estado = 'Falló'; txt = "$fileName incompleto ($len de $fileSize bytes)"; copied = 0 } }
        if ($hash) {
            St 'Copiando' "Verificando hash SHA256 de $fileName"
            $hr = (Get-FileHash -LiteralPath $tmp -Algorithm SHA256).Hash
            if ($hr -ne $hash) { Remove-Item -LiteralPath $tmp -Force -ErrorAction SilentlyContinue; return @{ estado = 'Falló'; txt = "${fileName}: el hash no coincide (copia corrupta)"; copied = 0 } }
        }
        if (Test-Path -LiteralPath $dest) { Remove-Item -LiteralPath $dest -Force }
        Rename-Item -LiteralPath $tmp -NewName $fileName
        return @{ estado = 'Completado'; txt = "$fileName -> $destLocal ($(Fmt-MB $fileSize))" + $(if ($hash) { ', hash OK' } else { '' }); copied = $fileSize }
    }

    # ---- Ejecuta un script (.ps1/.bat) en la tienda y FINALIZA con Fin. ----
    #   $extraArgs: argumentos extra para el script (p. ej. -Zip "..." -Rollback). Puede ir vacío.
    function Run-Script($scriptBytes, $scriptNombre, $scriptTipo, $extraArgs) {
        $raizRel = '\Despliegues\_scripts'
        $rel = $raizRel + '\' + $ctx.RunId
        $stage = $unc + $rel
        $stageLocal = 'D:' + $rel
        $sufSvc = 0

        # Lanza un comando en la tienda mediante un servicio temporal (como PsExec) y lo borra.
        function Invoke-Remoto([string]$cmdLine) {
            $script:sufSvc++
            $svcN = 'DespliegueTmp_' + ($ctx.RunId -replace '\W', '') + '_' + ($ip -replace '\.', '') + '_' + $script:sufSvc
            $o = & sc.exe "\\$ip" create $svcN binPath= ('cmd.exe /c start /b ' + $cmdLine) start= demand 2>&1
            if ($LASTEXITCODE -ne 0) { return @{ ok = $false; txt = (($o | Out-String).Trim() -replace '\s+', ' '); svc = $null } }
            $o2 = & sc.exe "\\$ip" start $svcN 2>&1      # cmd no es un servicio real: el error 1053 es esperado
            return @{ ok = $true; txt = (($o2 | Out-String).Trim() -replace '\s+', ' '); svc = $svcN }
        }
        function Remove-Svc($n) { if ($n) { $null = & sc.exe "\\$ip" delete $n 2>&1 } }

        # --- Tarea programada: lanza el script localmente en la tienda (como SYSTEM), sin ventana.
        #     Windows la ejecuta de forma local, no la ve como "ejecución desde una máquina remota".
        function Get-UserRemoto {
            $c = $ctx.Creds[[int]($it.credencial -replace '\D', '') - 1]
            $u = $c.UserName
            if ($u.StartsWith('.\')) { $u = "$ip\" + $u.Substring(2) } elseif ($u -notmatch '\\|@') { $u = "$ip\$u" }
            $bstr = [Runtime.InteropServices.Marshal]::SecureStringToBSTR($c.Password)
            try { $pw = [Runtime.InteropServices.Marshal]::PtrToStringBSTR($bstr) } finally { [Runtime.InteropServices.Marshal]::ZeroFreeBSTR($bstr) }
            return @{ u = $u; pw = $pw }
        }
        function New-TareaRemota([string]$tn, [string]$cmdLine) {
            $cr = Get-UserRemoto
            $o1 = & schtasks.exe /create /s $ip /u $cr.u /p $cr.pw /tn $tn /tr $cmdLine /sc ONCE /st 00:00 /ru SYSTEM /rl HIGHEST /f 2>&1
            if ($LASTEXITCODE -ne 0) { return @{ ok = $false; txt = (($o1 | Out-String).Trim() -replace '\s+', ' ') } }
            $o2 = & schtasks.exe /run /s $ip /u $cr.u /p $cr.pw /tn $tn 2>&1
            if ($LASTEXITCODE -ne 0) { return @{ ok = $false; txt = (($o2 | Out-String).Trim() -replace '\s+', ' ') } }
            return @{ ok = $true; txt = (($o2 | Out-String).Trim() -replace '\s+', ' ') }
        }
        function End-TareaRemota([string]$tn) { $cr = Get-UserRemoto; $null = & schtasks.exe /end /s $ip /u $cr.u /p $cr.pw /tn $tn 2>&1 }
        function Remove-Tarea([string]$tn) { if ($tn) { $cr = Get-UserRemoto; $null = & schtasks.exe /delete /s $ip /u $cr.u /p $cr.pw /tn $tn /f 2>&1 } }

        # Detiene en la tienda los procesos lanzados desde D:\Despliegues\_scripts (y sus hijos).
        #   modo 'actual'   : solo los de esta ejecución
        #   modo 'anterior' : los de ejecuciones anteriores que quedaron pegadas
        function Stop-Remoto([string]$modo) {
            $kr = Join-Path $stage 'kill.done'
            Remove-Item -LiteralPath $kr -Force -ErrorAction SilentlyContinue
            $r = Invoke-Remoto ('powershell.exe -NoProfile -NonInteractive -ExecutionPolicy Bypass -File ' + $stageLocal + '\kill.ps1 -Modo ' + $modo + ' -RunId ' + $ctx.RunId)
            $lim = (Get-Date).AddSeconds(40)
            while (-not (Test-Path -LiteralPath $kr) -and (Get-Date) -lt $lim) { Start-Sleep -Seconds 1 }
            Remove-Svc $r.svc
            if (Test-Path -LiteralPath $kr) { return ([IO.File]::ReadAllText($kr)).Trim() }
            return 'no se confirmó la detención'
        }

        New-Item -ItemType Directory -Path $stage -Force | Out-Null
        [IO.File]::WriteAllBytes((Join-Path $stage $scriptNombre), $scriptBytes)
        $kill = @'
param([string]$Modo = 'actual', [string]$RunId = '')
$aqui = Split-Path -Parent $MyInvocation.MyCommand.Path
$n = 0
try {
    $todos = @(Get-WmiObject Win32_Process)
    if ($Modo -eq 'actual') {
        $raices = @($todos | Where-Object { $_.CommandLine -and $_.CommandLine -like "*_scripts\$RunId\run.cmd*" })
    } else {
        $raices = @($todos | Where-Object { $_.CommandLine -and $_.CommandLine -like '*\Despliegues\_scripts\*' -and $_.CommandLine -notlike "*$RunId*" -and $_.ProcessId -ne $PID })
    }
    function Stop-Arbol($id) {
        foreach ($h in @($todos | Where-Object { $_.ParentProcessId -eq $id })) { Stop-Arbol $h.ProcessId }
        try { Stop-Process -Id $id -Force -ErrorAction Stop; $script:n++ } catch {}
    }
    foreach ($r in $raices) { Stop-Arbol $r.ProcessId }
    $txt = "procesos detenidos: $n"
} catch { $txt = 'error al detener: ' + $_.Exception.Message }
[IO.File]::WriteAllText((Join-Path $aqui 'kill.done'), $txt)
'@
        [IO.File]::WriteAllText((Join-Path $stage 'kill.ps1'), $kill, [Text.Encoding]::ASCII)
        $args = if ($extraArgs) { ' ' + $extraArgs } else { '' }
        if ($scriptTipo -eq 'ps1') {
            $linea = 'powershell.exe -NoProfile -NonInteractive -ExecutionPolicy Bypass -File "' + $scriptNombre + '"' + $args + ' < nul > "salida.log" 2>&1'
        } else {
            $linea = 'cmd.exe /c "' + $scriptNombre + '"' + $args + ' < nul > "salida.log" 2>&1'
        }
        $run = @(
            '@echo off',
            ('cd /d "' + $stageLocal + '"'),
            '>"iniciado.txt" echo %DATE% %TIME%',
            $linea,
            '>"exitcode.tmp" echo %ERRORLEVEL%',
            'move /y "exitcode.tmp" "exitcode.txt" >nul'
        ) -join "`r`n"
        [IO.File]::WriteAllText((Join-Path $stage 'run.cmd'), $run + "`r`n", [Text.Encoding]::ASCII)
        $runLocal = $stageLocal + '\run.cmd'

        # limpieza de ejecuciones anteriores que quedaron pegadas (carpetas sin exitcode.txt o servicios temporales viejos)
        $raizUnc = $unc + $raizRel
        $viejas = @(Get-ChildItem -LiteralPath $raizUnc -Directory -Force -ErrorAction SilentlyContinue |
                    Where-Object { $_.Name -ne $ctx.RunId -and -not (Test-Path -LiteralPath (Join-Path $_.FullName 'exitcode.txt')) })
        $svcViejos = @()
        if ($ctx.Metodo -ne 'winrm') {
            $q = & sc.exe "\\$ip" query type= service state= all 2>&1
            $svcViejos = @($q | ForEach-Object { if ("$_" -match 'SERVICE_NAME:\s*(DespliegueTmp_\S+)') { $Matches[1] } })
        }
        if ($viejas.Count -or $svcViejos.Count) {
            St 'Ejecutando' 'Limpiando una ejecución anterior que quedó pegada en esta tienda'
            $res = ''
            if ($viejas.Count -and $ctx.Metodo -ne 'winrm') { $res = Stop-Remoto 'anterior' }
            foreach ($sv in $svcViejos) { Remove-Svc $sv }
            foreach ($v in $viejas) { Remove-Item -LiteralPath $v.FullName -Recurse -Force -ErrorAction SilentlyContinue }
            $it.salida = "[Limpieza previa] carpetas: $($viejas.Count), servicios temporales: $($svcViejos.Count), $res`r`n"
        }

        St 'Ejecutando' ("Iniciando $scriptNombre")
        $svc = $null; $job = $null; $tarea = $null; $arranque = ''
        if ($ctx.Metodo -eq 'winrm') {
            if (-not (Test-Port $ip 5985 2500)) { Fin 'Sin conexión' 'Puerto 5985 (WinRM) cerrado. Use el método "Servicio temporal por SMB".'; return }
            $c = $ctx.Creds[[int]($it.credencial -replace '\D', '') - 1]
            $u = $c.UserName
            if ($u.StartsWith('.\')) { $u = "$ip\" + $u.Substring(2) } elseif ($u -notmatch '\\|@') { $u = "$ip\$u" }
            $pc = New-Object System.Management.Automation.PSCredential($u, $c.Password)
            try {
                $job = Invoke-Command -ComputerName $ip -Credential $pc -ScriptBlock { param($p) & cmd.exe /c $p } -ArgumentList $runLocal -AsJob -ErrorAction Stop
            } catch { Fin 'Falló' ('WinRM: ' + $_.Exception.Message); return }
        } elseif ($ctx.Metodo -eq 'tarea') {
            $tn = 'DespliegueTmp_' + ($ctx.RunId -replace '\W', '') + '_' + ($ip -replace '\.', '')
            $r = New-TareaRemota $tn ('cmd.exe /c ' + $runLocal)
            if (-not $r.ok) { Fin 'Falló' ('No se pudo crear la tarea programada en la tienda: ' + $r.txt); return }
            $tarea = $tn; $arranque = $r.txt
        } else {
            $r = Invoke-Remoto ('cmd.exe /c ' + $runLocal)
            if (-not $r.ok) { Fin 'Falló' ('No se pudo crear el servicio temporal en la tienda: ' + $r.txt); return }
            $svc = $r.svc; $arranque = $r.txt
        }

        $exitFile = Join-Path $stage 'exitcode.txt'
        $iniFile = Join-Path $stage 'iniciado.txt'
        $logVivo = Join-Path $stage 'salida.log'
        $limite = (Get-Date).AddSeconds($ctx.Timeout)
        $seg = 0; $motivo = ''
        $previa = [string]$it.salida
        while (-not (Test-Path -LiteralPath $exitFile)) {
            Start-Sleep -Seconds 2; $seg += 2
            if ($ctx.Cancelar) { $motivo = 'cancelado'; break }
            if ((Get-Date) -ge $limite) { $motivo = 'tiempo'; break }
            if ($seg -ge 45 -and -not (Test-Path -LiteralPath $iniFile)) { $motivo = 'noinicio'; break }
            if ($job -and $job.State -eq 'Failed') { $motivo = 'winrm'; break }
            # salida en vivo: lo que el script va imprimiendo se muestra mientras corre
            $linea = ''
            try {
                if (Test-Path -LiteralPath $logVivo) {
                    $fsv = [IO.File]::Open($logVivo, 'Open', 'Read', 'ReadWrite')
                    try { $bv = New-Object byte[] ([Math]::Min($fsv.Length, 200000)); [void]$fsv.Read($bv, 0, $bv.Length) } finally { $fsv.Close() }
                    $tv = Bytes-Text $bv
                    $it.salida = $previa + $tv
                    $linea = (($tv -split "`r?`n") | Where-Object { $_.Trim() } | Select-Object -Last 1)
                }
            } catch {}
            $it.detalle = "[$seg s] " + $(if ($linea) { $linea.Trim() } elseif (Test-Path -LiteralPath $iniFile) { "Ejecutando $scriptNombre (aún sin salida)" } else { 'Esperando que arranque en la tienda...' })
        }

        $detenido = ''
        if ($motivo -and $motivo -ne 'noinicio') {
            St 'Ejecutando' 'Deteniendo el proceso en la tienda...'
            if ($job) { Stop-Job $job -ErrorAction SilentlyContinue; $detenido = 'sesión WinRM cerrada' }
            else { if ($tarea) { End-TareaRemota $tarea }; $detenido = Stop-Remoto 'actual' }
        }
        Remove-Svc $svc
        Remove-Tarea $tarea
        if ($job) { Remove-Job $job -Force -ErrorAction SilentlyContinue }

        $salida = $previa
        if (Test-Path -LiteralPath $logVivo) { $salida += Bytes-Text ([IO.File]::ReadAllBytes($logVivo)) }
        if ($job -and $motivo -eq 'winrm') { $salida += "`r`n[WinRM] " + ($job.ChildJobs[0].JobStateInfo.Reason.Message) }
        if ($salida.Length -gt 20000) { $salida = $salida.Substring(0, 20000) + "`r`n[... salida recortada ...]" }
        $it.salida = $salida
        $ultimas = (($salida -split "`r?`n") | Where-Object { $_.Trim() } | Select-Object -Last 3) -join ' | '

        if (Test-Path -LiteralPath $exitFile) {
            $code = [int](([IO.File]::ReadAllText($exitFile)).Trim())
            if (-not $ctx.Conservar) { Remove-Item -LiteralPath $stage -Recurse -Force -ErrorAction SilentlyContinue }
            $txt = "Código $code" + $(if ($ultimas) { ": $ultimas" } else { '' })
            if ($code -eq 0) { Fin 'Completado' $txt }
            elseif ($code -eq 2) { Fin 'No aplica' $txt }
            else { Fin 'Falló' $txt }
        } elseif ($motivo -eq 'cancelado') {
            Fin 'Cancelado' ("Cancelado por el usuario a los $seg s ($detenido). Última salida: $ultimas")
        } elseif ($motivo -eq 'noinicio') {
            Remove-Item -LiteralPath $stage -Recurse -Force -ErrorAction SilentlyContinue
            $via = if ($ctx.Metodo -eq 'tarea') { 'tarea programada' } elseif ($ctx.Metodo -eq 'winrm') { 'WinRM' } else { 'servicio temporal' }
            Fin 'Falló' ("El script no arranco en la tienda en 45 s ($via): $arranque. Puede ser el antivirus (EDR) que bloqueo la ejecucion. Pruebe otro metodo o pida una exclusion.")
        } elseif ($motivo -eq 'winrm') {
            Fin 'Falló' ("WinRM: $ultimas")
        } else {
            Fin 'Falló' ("Tiempo agotado ({0} s): proceso detenido en la tienda ({1}). Última salida: {2}" -f $ctx.Timeout, $detenido, $ultimas)
        }
    }

    if ($ctx.Cancelar) { $it.estado = 'Cancelado'; $it.detalle = 'Cancelado por el usuario antes de iniciar'; $it.progreso = 100; $it.final = $true; return }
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
            if ($todasAuth) {
                if (@($codes | Where-Object { $_ -ne 5 }).Count -eq 0) {
                    Fin 'Credenciales inválidas' 'Acceso denegado a D$ con todas las cuentas. No parece contraseña incorrecta: la cuenta no tiene permiso remoto de administrador en este equipo (cuenta deshabilitada, no es administrador o restricción UAC remota).'
                } else { Fin 'Credenciales inválidas' ('Ninguna credencial fue aceptada (usuario o contraseña incorrectos): ' + $msgs[-1]) }
                return
            }
            Fin 'Falló' ('No se pudo conectar a D$: ' + $msgs[-1]); return
        }

        # ¿la tienda es Papa Johns? (nombre empieza con PJ o IP en el segmento 10.89.x.x)
        $esPJ = ($it.marca -match '(?i)papa') -or ($it.codigo -match '(?i)^PJ') -or ($it.tienda -match '(?i)^\s*PJ') -or ($it.ip -match '^10\.89\.')

        # 3) acción
        switch ($ctx.Accion) {

            'copiar' {
                $archs = @($ctx.Archivos)
                if ($archs.Count -eq 0) { Fin 'Falló' 'No se indicó ningún archivo a copiar'; return }
                $grand = [int64]0; foreach ($a in $archs) { $grand += [int64]$a.FileSize }
                $base = [int64]0; $textos = @(); $oks = 0; $oms = 0; $fail = 0
                foreach ($a in $archs) {
                    $r = Copy-UnArchivo $a.Local $a.FileName ([int64]$a.FileSize) $a.Hash $ctx.DestRel $base $grand
                    $base += [int64]$a.FileSize
                    $textos += $r.txt
                    if ($r.estado -eq 'Completado') { $oks++ } elseif ($r.estado -eq 'Omitido') { $oms++ } else { $fail++ }
                }
                $txt = $textos -join ' | '
                if ($fail -gt 0) {
                    if ($oks -gt 0 -or $oms -gt 0) { Fin 'Falló' ("$oks copiado(s), $oms omitido(s), $fail con error. $txt") }
                    else { Fin 'Falló' $txt }
                    return
                }
                $estado = if ($oks -gt 0) { 'Completado' } else { 'Omitido' }
                if ($ctx.DepurarAuto) { St 'Depurando' $txt; $d = Invoke-Depurar $unc $ctx.DepurarDias $false; $txt += ' | ' + $d.texto }
                if ($archs.Count -gt 1) { $txt = "$($archs.Count) archivos: $txt" }
                Fin $estado $txt
            }

            'depurar' {
                St 'Depurando' 'Revisando D:\Despliegues'
                $r = Invoke-Depurar $unc $ctx.DepurarDias $ctx.DepurarSimular
                if ($r.ok) { Fin 'Completado' $r.texto } else { Fin 'Falló' $r.texto }
            }

            'script' {
                Run-Script $ctx.ScriptBytes $ctx.ScriptNombre $ctx.ScriptTipo ''
            }

            'desplegar' {
                $extra = ''
                if ($esPJ) { $extra = ' -ConImpresionEtiqueta' }

                if ($ctx.Rollback) {
                    St 'Ejecutando' 'Revirtiendo el último despliegue en la tienda'
                    Run-Script $ctx.DeployBytes $ctx.DeployNombre 'ps1' ('-Rollback' + $extra)
                    return
                }

                # 1) copiar el .zip de componentes a D:\Despliegues\<fecha>
                $r = Copy-UnArchivo $ctx.Local $ctx.FileName ([int64]$ctx.FileSize) $ctx.Hash $ctx.DestRel 0 ([int64]$ctx.FileSize)
                if ($r.estado -eq 'Falló') { Fin 'Falló' ('No se pudo copiar el .zip: ' + $r.txt); return }
                $zipLocal = 'D:' + $ctx.DestRel + '\' + $ctx.FileName

                # 2) solo copiar, o copiar y ejecutar el despliegue
                if ($ctx.Modo -eq 'solo') {
                    $txt = $r.txt + ' | Copiado. Listo para desplegar (no se ejecutó el script).'
                    if ($ctx.DepurarAuto) { St 'Depurando' $txt; $d = Invoke-Depurar $unc $ctx.DepurarDias $false; $txt += ' | ' + $d.texto }
                    Fin 'Completado' $txt
                    return
                }
                St 'Ejecutando' 'Componentes copiados; iniciando el despliegue en la tienda'
                $it.salida = "[Copia] $($r.txt)`r`n"
                Run-Script $ctx.DeployBytes $ctx.DeployNombre 'ps1' ('-Zip "' + $zipLocal + '"' + $extra)
            }
        }
    } catch {
        Fin 'Falló' ('Error: ' + $_.Exception.Message)
    } finally {
        if ($drv) { Remove-PSDrive -Name $drv.Name -Scope Script -Force -ErrorAction SilentlyContinue }
        if (-not $it.final) { Fin 'Falló' 'Terminó sin resultado' }
    }
}


# ---------------------------------------------------------------- estado del trabajo en curso
$Acciones = @{ script = 'Ejecutar script'; copiar = 'Copiar archivo'; depurar = 'Depurar D:\Despliegues'; desplegar = 'Desplegar componentes' }
$S = @{ Items = $null; Ctx = $null; Pool = $null; Jobs = $null; Meta = $null; Guardado = $true; Hechos = 0 }
$Colores = @{ 'Completado' = 'Green'; 'Omitido' = 'DarkYellow'; 'No aplica' = 'DarkYellow'; 'Falló' = 'Red'; 'Sin conexión' = 'Magenta'; 'Credenciales inválidas' = 'Magenta'; 'Cancelado' = 'DarkGray' }

function Test-Ocupado { return ($S.Items -and @($S.Items | Where-Object { -not $_.final }).Count -gt 0) }

function Get-Snapshot {
    if (-not $S.Items) { return @{ meta = $null; items = @() } }
    $ocupado = Test-Ocupado      # antes de copiar los estados: así 'terminado' nunca llega con estados viejos
    $snap = @()
    foreach ($h in $S.Items) { $snap += [ordered]@{
        marca = $h.marca; codigo = $h.codigo; tienda = $h.tienda; ip = $h.ip; sistema = $h.sistema
        estado = $h.estado; detalle = $h.detalle; credencial = $h.credencial; progreso = $h.progreso
        inicio = $h.inicio; fin = $h.fin; salida = $h.salida } }
    $m = $S.Meta
    $m.actualizado = (Get-Date).ToString('s')
    $m.terminado = -not $ocupado
    $m.cancelado = [bool]$S.Ctx.Cancelar
    return [ordered]@{ meta = $m; items = $snap }
}

function Start-Trabajo($cfg) {
    $ctx = [hashtable]::Synchronized(@{})
    $runId = (Get-Date).ToString('yyyyMMdd-HHmmss') + '-' + ([guid]::NewGuid().ToString('N').Substring(0, 4))
    $ctx.Accion = $cfg.accion; $ctx.RunId = $runId; $ctx.Fecha = (Get-Date).ToString('yyyy-MM-dd')
    $ctx.Timeout = [int]$cfg.timeoutSeg; $ctx.Metodo = $cfg.metodo; $ctx.Conservar = [bool]$cfg.conservar
    $ctx.DepurarDias = [int]$cfg.depurar.dias; $ctx.DepurarSimular = [bool]$cfg.depurar.simular; $ctx.DepurarAuto = [bool]$cfg.depurar.auto
    $ctx.Creds = @($Creds); $ctx.Cancelar = $false
    $desc = $Acciones[$cfg.accion]
    if ($cfg.accion -eq 'script') {
        $ctx.ScriptNombre = $cfg.script.nombre; $ctx.ScriptTipo = $cfg.script.tipo
        $ctx.ScriptBytes = [Convert]::FromBase64String($cfg.script.b64)
        $desc += ': ' + $cfg.script.nombre
    } elseif ($cfg.accion -eq 'copiar') {
        $ctx.Existe = $cfg.existe
        $ctx.DestRel = $(switch ($cfg.destino) { 'raiz' { '' } 'imagenes' { '\PixelPos\Imagen_Talones' } default { '\Despliegues' } })
        if ($cfg.subcarpetaFecha -and $cfg.destino -ne 'imagenes') { $ctx.DestRel += '\' + $ctx.Fecha }
        $arr = if ($cfg.archivos) { @($cfg.archivos) } elseif ($cfg.archivo) { @($cfg.archivo) } else { @() }
        if ($arr.Count -eq 0) { throw 'No se indicó ningún archivo a copiar.' }
        $lista = New-Object System.Collections.ArrayList
        foreach ($a in $arr) {
            $local = Join-Path $DirArch ([IO.Path]::GetFileName($a.nombre))
            if (-not (Test-Path -LiteralPath $local)) { throw "El archivo '$($a.nombre)' no se subió al agente." }
            $fi = Get-Item -LiteralPath $local
            if ($fi.Length -ne [int64]$a.tamano) { throw "El archivo '$($a.nombre)' se recibió incompleto ($($fi.Length) de $($a.tamano) bytes)." }
            $h = $null
            if ($cfg.verificarHash) { $h = (Get-FileHash -LiteralPath $fi.FullName -Algorithm SHA256).Hash }
            [void]$lista.Add(@{ Local = $fi.FullName; FileName = $fi.Name; FileSize = [int64]$fi.Length; Hash = $h })
        }
        $ctx.Archivos = @($lista)
        $desc += ': ' + (($lista | ForEach-Object { $_.FileName }) -join ', ') + ' -> D:' + $ctx.DestRel
    } elseif ($cfg.accion -eq 'desplegar') {
        $ctx.Modo = [string]$cfg.modo; $ctx.Rollback = [bool]$cfg.rollback
        $ctx.DeployBytes = [Convert]::FromBase64String($cfg.scriptDespliegue.b64)
        $ctx.DeployNombre = $cfg.scriptDespliegue.nombre
        if ($ctx.Rollback) {
            $desc = 'Revertir último despliegue'
        } else {
            $a = $cfg.archivo
            $local = Join-Path $DirArch ([IO.Path]::GetFileName($a.nombre))
            if (-not (Test-Path -LiteralPath $local)) { throw "El .zip '$($a.nombre)' no se subió al agente." }
            $fi = Get-Item -LiteralPath $local
            if ($fi.Length -ne [int64]$a.tamano) { throw "El .zip se recibió incompleto ($($fi.Length) de $($a.tamano) bytes)." }
            $ctx.Local = $fi.FullName; $ctx.FileName = $fi.Name; $ctx.FileSize = [int64]$fi.Length; $ctx.Existe = 'sobrescribir'
            $ctx.DestRel = '\Despliegues\' + $ctx.Fecha
            $ctx.Hash = $null
            if ($cfg.verificarHash) { $ctx.Hash = (Get-FileHash -LiteralPath $fi.FullName -Algorithm SHA256).Hash }
            $desc += ($(if ($ctx.Modo -eq 'solo') { ' (solo copiar el .zip): ' } else { ' (copiar y ejecutar): ' })) + $fi.Name
        }
    } elseif ($cfg.accion -eq 'depurar') {
        $desc += " (> $($ctx.DepurarDias) días" + $(if ($ctx.DepurarSimular) { ', simulación)' } else { ')' })
    } else { throw "Acción desconocida: $($cfg.accion)" }

    $items = New-Object System.Collections.ArrayList
    foreach ($t in @($cfg.tiendas)) {
        $h = [hashtable]::Synchronized(@{})
        $h.marca = $t.marca; $h.codigo = $t.codigo; $h.tienda = $t.tienda; $h.ip = $t.ip; $h.sistema = $t.sistema
        $h.estado = 'Pendiente'; $h.detalle = ''; $h.credencial = ''; $h.progreso = 0
        $h.inicio = ''; $h.fin = ''; $h.salida = ''; $h.final = $false
        [void]$items.Add($h)
    }
    if ($items.Count -eq 0) { throw 'No se recibieron tiendas.' }
    if ($S.Pool) { try { $S.Pool.Close(); $S.Pool.Dispose() } catch {} }
    $pool = [runspacefactory]::CreateRunspacePool(1, [Math]::Max(1, [Math]::Min(30, [int]$cfg.paralelo)))
    $pool.Open()
    $jobs = @()
    foreach ($it in $items) {
        $ps = [powershell]::Create(); $ps.RunspacePool = $pool
        [void]$ps.AddScript($Worker).AddArgument($it).AddArgument($ctx)
        $jobs += @{ ps = $ps; handle = $ps.BeginInvoke(); it = $it; listo = $false }
    }
    $S.Items = $items; $S.Ctx = $ctx; $S.Pool = $pool; $S.Jobs = $jobs; $S.Guardado = $false; $S.Hechos = 0
    $S.Meta = [ordered]@{ runId = $runId; accion = $cfg.accion; accionTexto = $desc; inicio = (Get-Date).ToString('s')
        actualizado = ''; terminado = $false; cancelado = $false; total = $items.Count; equipo = $env:COMPUTERNAME; agente = $true }
    Write-Titulo ("{0} | {1} tiendas | id {2}" -f $desc, $items.Count, $runId)
    return $runId
}

function Update-Trabajo {
    if (-not $S.Jobs) { return }
    foreach ($j in $S.Jobs) {
        if (-not $j.listo -and $j.handle.IsCompleted) {
            try { [void]$j.ps.EndInvoke($j.handle) } catch { if (-not $j.it.final) { $j.it.estado = 'Falló'; $j.it.detalle = $_.Exception.Message; $j.it.final = $true } }
            $j.ps.Dispose(); $j.listo = $true; $S.Hechos++
            $c = $Colores[$j.it.estado]; if (-not $c) { $c = 'Gray' }
            Write-Host ("[{0,3}/{1}] {2,-34} {3,-15} " -f $S.Hechos, $S.Jobs.Count, ($j.it.tienda -replace '^(.{34}).*', '$1'), $j.it.ip) -NoNewline
            Write-Host ("{0,-22}" -f $j.it.estado) -ForegroundColor $c -NoNewline
            Write-Host (" {0}" -f $j.it.detalle) -ForegroundColor DarkGray
        }
    }
    if (-not $S.Guardado -and -not (Test-Ocupado)) {
        $S.Guardado = $true
        try { $S.Pool.Close(); $S.Pool.Dispose(); $S.Pool = $null } catch {}
        $snap = Get-Snapshot
        $id = $S.Meta.runId
        $json = ConvertTo-Json -Depth 5 -InputObject $snap
        [IO.File]::WriteAllText((Join-Path $DirRes "resultado_$id.json"), $json, (New-Object Text.UTF8Encoding $false))
        $S.Items | ForEach-Object { New-Object psobject -Property ([ordered]@{
            Marca = $_.marca; Codigo = $_.codigo; Tienda = $_.tienda; IP = $_.ip; Sistema = $_.sistema
            Estado = $_.estado; Credencial = $_.credencial; Detalle = $_.detalle; Inicio = $_.inicio; Fin = $_.fin }) } |
            Export-Csv -LiteralPath (Join-Path $DirRes "resultado_$id.csv") -NoTypeInformation -Delimiter ';' -Encoding UTF8
        Write-Host ''
        $S.Items | Group-Object { $_.estado } | Sort-Object Count -Descending | ForEach-Object {
            $c = $Colores[$_.Name]; if (-not $c) { $c = 'Gray' }
            Write-Host ("  {0,-24} {1,4}" -f $_.Name, $_.Count) -ForegroundColor $c
        }
        Write-Host ("  Informe guardado en {0}" -f $DirRes) -ForegroundColor DarkGray
        Write-Host '  Esperando órdenes de la web...' -ForegroundColor Cyan
    }
}

# ---------------------------------------------------------------- HTTP
function Send-Json($ctxHttp, [int]$code, $obj) {
    $res = $ctxHttp.Response
    $res.StatusCode = $code
    $res.ContentType = 'application/json; charset=utf-8'
    $bytes = [Text.Encoding]::UTF8.GetBytes((ConvertTo-Json -Depth 6 -Compress -InputObject $obj))
    $res.ContentLength64 = $bytes.Length
    $res.OutputStream.Write($bytes, 0, $bytes.Length)
    $res.OutputStream.Close()
}

function Read-Body($req) {
    $sr = New-Object IO.StreamReader($req.InputStream, [Text.Encoding]::UTF8)
    try { return $sr.ReadToEnd() } finally { $sr.Close() }
}

function Invoke-Peticion($hc) {
    $req = $hc.Request; $res = $hc.Response
    $origin = $req.Headers['Origin']
    if ($origin) {
        if ($Origenes -notcontains $origin) { Send-Json $hc 403 @{ error = "Origen no autorizado: $origin" }; return }
        $res.AddHeader('Access-Control-Allow-Origin', $origin)
        $res.AddHeader('Vary', 'Origin')
        $res.AddHeader('Access-Control-Allow-Headers', 'Content-Type, X-Token, X-Nombre, X-Reset')
        $res.AddHeader('Access-Control-Allow-Methods', 'GET, POST, OPTIONS')
        $res.AddHeader('Access-Control-Allow-Private-Network', 'true')
        $res.AddHeader('Access-Control-Max-Age', '600')
    }
    if ($req.HttpMethod -eq 'OPTIONS') { $res.StatusCode = 204; $res.Close(); return }
    $ruta = $req.Url.AbsolutePath.TrimEnd('/')

    if ($ruta -eq '/api/ping') { Send-Json $hc 200 @{ ok = $true; app = 'DespliegueTiendas'; version = $Version }; return }
    if ($req.Headers['X-Token'] -ne $Token) { Send-Json $hc 401 @{ error = 'Código de vinculación incorrecto' }; return }

    switch ($ruta) {
        '/api/estado' {
            Send-Json $hc 200 @{ ok = $true; version = $Version; equipo = $env:COMPUTERNAME; credenciales = $Creds.Count; usuarios = @($Creds | ForEach-Object { $_.UserName } | Select-Object -Unique); ocupado = (Test-Ocupado); runId = $(if ($S.Meta) { $S.Meta.runId } else { $null }) }
        }
        '/api/subir' {
            if (Test-Ocupado) { Send-Json $hc 409 @{ error = 'Hay una ejecución en curso' }; return }
            $nombre = [IO.Path]::GetFileName([uri]::UnescapeDataString([string]$req.Headers['X-Nombre']))
            if (-not $nombre) { Send-Json $hc 400 @{ error = 'Falta el nombre del archivo' }; return }
            # X-Reset: '0' = agregar a los ya recibidos (varios archivos); otro valor o ausente = empezar de cero
            if ([string]$req.Headers['X-Reset'] -ne '0') { Get-ChildItem -LiteralPath $DirArch -File | Remove-Item -Force -ErrorAction SilentlyContinue }
            $dest = Join-Path $DirArch $nombre
            Write-Host ("  Recibiendo archivo {0}..." -f $nombre) -ForegroundColor DarkGray
            $fs = [IO.File]::Open($dest, 'Create', 'Write', 'None')
            try { $req.InputStream.CopyTo($fs, 4MB) } finally { $fs.Close(); $req.InputStream.Close() }
            $len = (Get-Item -LiteralPath $dest).Length
            Write-Host ("  Archivo recibido: {0} ({1:N1} MB)" -f $nombre, ($len / 1MB)) -ForegroundColor DarkGray
            Send-Json $hc 200 @{ ok = $true; nombre = $nombre; tamano = $len }
        }
        '/api/ejecutar' {
            if (Test-Ocupado) { Send-Json $hc 409 @{ error = 'Ya hay una ejecución en curso. Espere a que termine o cancélela.' }; return }
            try {
                $cfg = (Read-Body $req) | ConvertFrom-Json
                $id = Start-Trabajo $cfg
                Send-Json $hc 200 @{ ok = $true; runId = $id }
            } catch { Send-Json $hc 400 @{ error = $_.Exception.Message } }
        }
        '/api/progreso' { Send-Json $hc 200 (Get-Snapshot) }
        '/api/cancelar' {
            if ($S.Ctx) { $S.Ctx.Cancelar = $true; Write-Host '  Cancelación solicitada: se detienen los procesos en curso en las tiendas y no se inician más.' -ForegroundColor Yellow }
            Send-Json $hc 200 @{ ok = $true }
        }
        '/api/liberar' {
            # último recurso: deja libre el agente aunque alguna tienda no responda a la cancelación
            if ($S.Ctx) { $S.Ctx.Cancelar = $true }
            if ($S.Jobs) { foreach ($j in $S.Jobs) { if (-not $j.listo) { try { [void]$j.ps.BeginStop($null, $null) } catch {}; $j.listo = $true; $S.Hechos++ } } }
            if ($S.Items) { foreach ($h in $S.Items) { if (-not $h.final) {
                $h.estado = 'Cancelado'; $h.progreso = 100; $h.fin = (Get-Date).ToString('s')
                $h.detalle = 'Liberado a la fuerza. Si el proceso sigue en la tienda, se limpia en la próxima ejecución.'; $h.final = $true } } }
            $S.Pool = $null
            Write-Host '  Agente liberado a la fuerza desde la web.' -ForegroundColor Yellow
            Send-Json $hc 200 @{ ok = $true }
        }
        '/api/apagar' {
            if (Test-Ocupado) { Send-Json $hc 409 @{ error = 'Hay una ejecución en curso' }; return }
            Send-Json $hc 200 @{ ok = $true }
            $script:Apagar = $true
        }
        default { Send-Json $hc 404 @{ error = 'Ruta no encontrada' } }
    }
}

# Si ya hay otro agente abierto (por ejemplo una versión anterior), se cierra para dejar paso a este.
function Stop-AgenteAnterior {
    try {
        $rq = [Net.HttpWebRequest]::Create("http://localhost:$Puerto/api/apagar")
        $rq.Method = 'POST'; $rq.Timeout = 3000; $rq.ContentLength = 0; $rq.Headers.Add('X-Token', $Token)
        $rq.GetResponse().Close()
        Start-Sleep -Seconds 2
    } catch {}
    try {
        Get-WmiObject Win32_Process -Filter "Name='powershell.exe' OR Name='pwsh.exe'" |
            Where-Object { $_.ProcessId -ne $PID -and $_.CommandLine -match 'Agente[^\\]*\.ps1' } |
            ForEach-Object { Write-Host ("  Cerrando agente anterior (PID {0})" -f $_.ProcessId) -ForegroundColor Yellow; Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue }
        Start-Sleep -Seconds 2
    } catch {}
}

$Listener = $null
for ($intento = 1; $intento -le 2 -and -not $Listener; $intento++) {
    $l = New-Object Net.HttpListener
    $l.Prefixes.Add("http://localhost:$Puerto/")
    try { $l.Start(); $Listener = $l } catch {
        $l.Close()
        if ($intento -eq 1) { Write-Host '  Hay otro agente abierto en este PC: se cierra para usar esta versión...' -ForegroundColor Yellow; Stop-AgenteAnterior }
        else {
            Write-Host ("  No se pudo abrir el puerto {0}: {1}" -f $Puerto, $_.Exception.Message) -ForegroundColor Red
            Write-Host '  Cierre todas las ventanas del agente (o reinicie sesión) y vuelva a abrir Iniciar-Agente.cmd.' -ForegroundColor Yellow
            Read-Host '  Enter para salir'; exit 1
        }
    }
}
$script:Apagar = $false

Write-Host ''
Write-Host '  Agente listo en este PC.' -ForegroundColor Green
Write-Host ("  Credenciales : {0}" -f (($Creds | ForEach-Object { $_.UserName }) -join '  ->  '))
Write-Host ''
Write-Host '  CÓDIGO DE VINCULACIÓN (péguelo una vez en la web):' -ForegroundColor Yellow
Write-Host ("        {0}" -f $Token) -ForegroundColor White -BackgroundColor DarkBlue
Write-Host ''
Write-Host '  Web: https://nva-15.github.io/Despliegue_Tiendas/' -ForegroundColor Cyan
Write-Host '  Deje esta ventana abierta mientras trabaja. Para cerrar: Ctrl+C o cierre la ventana.' -ForegroundColor DarkGray
Write-Host '  Esperando órdenes de la web...' -ForegroundColor Cyan

try {
    while ($Listener.IsListening -and -not $script:Apagar) {
        $t = $Listener.GetContextAsync()
        while (-not $t.Wait(500)) { Update-Trabajo }
        $hc = $t.Result
        try { Invoke-Peticion $hc } catch {
            try { Send-Json $hc 500 @{ error = $_.Exception.Message } } catch {}
        }
        Update-Trabajo
    }
    if ($script:Apagar) { Write-Host '  Otro agente (más nuevo) pidió este puerto: cerrando esta ventana.' -ForegroundColor Yellow }
} finally {
    if ($S.Ctx) { $S.Ctx.Cancelar = $true }
    $Listener.Stop(); $Listener.Close()
}
