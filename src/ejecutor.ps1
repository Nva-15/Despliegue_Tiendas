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
#__WORKER__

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
