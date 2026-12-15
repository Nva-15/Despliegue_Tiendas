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
