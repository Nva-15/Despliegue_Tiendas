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
                $logVivo = Join-Path $stage 'salida.log'
                while (-not (Test-Path -LiteralPath $exitFile) -and (Get-Date) -lt $limite) {
                    Start-Sleep -Seconds 2; $seg += 2
                    # salida en vivo: lo que el script va imprimiendo se muestra mientras corre
                    $linea = ''
                    try {
                        if (Test-Path -LiteralPath $logVivo) {
                            $fsv = [IO.File]::Open($logVivo, 'Open', 'Read', 'ReadWrite')
                            try { $bv = New-Object byte[] ([Math]::Min($fsv.Length, 200000)); [void]$fsv.Read($bv, 0, $bv.Length) } finally { $fsv.Close() }
                            $tv = Bytes-Text $bv
                            $it.salida = $tv
                            $linea = (($tv -split "`r?`n") | Where-Object { $_.Trim() } | Select-Object -Last 1)
                        }
                    } catch {}
                    $it.detalle = "[$seg s] " + $(if ($linea) { $linea.Trim() } else { "Ejecutando $($ctx.ScriptNombre)" })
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
