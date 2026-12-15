# ==========================================================
#  Reinicio de servicios en tienda (para el agente Despliegue Tiendas)
#  - Sin ventana ni preguntas: corre como SYSTEM desde el agente.
#  - Compatible con PowerShell 2.0 o superior.
#  - Cada paso se imprime y se ve en vivo en la web.
#  Códigos de salida:
#     0 = todos los servicios quedaron en ejecución
#     1 = uno o más servicios con error
#     2 = ninguno de los servicios existe en este equipo (No aplica)
# ==========================================================

$Servicios  = @('APILocalService', 'ASSA_Comanda', 'ASSA_Sovos')   # agregue 'spooler' si también se reinicia
$TimeoutSeg = 60                                                    # espera máxima por servicio (detener / iniciar)

$ErrorActionPreference = 'Continue'
Add-Type -AssemblyName System.ServiceProcess
$Espera  = New-TimeSpan -Seconds $TimeoutSeg
$Errores = 0

$LogDir = Join-Path $env:ProgramData 'ReinicioServicios'
try { if (-not (Test-Path $LogDir)) { New-Item -ItemType Directory -Path $LogDir -Force -ErrorAction Stop | Out-Null } } catch { $LogDir = $env:TEMP }
$LogFile = Join-Path $LogDir ('Reinicio_{0}.log' -f (Get-Date -Format 'yyyyMMdd_HHmmss'))

# Escribe directo a la salida estándar: no se mezcla con los valores que devuelven las funciones
function Log([string]$m) {
    $l = '[{0}] {1}' -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $m
    [Console]::Out.WriteLine($l)
    try { Add-Content -Path $LogFile -Value $l -ErrorAction Stop } catch {}
}

function Msg($err) {
    $e = $err.Exception
    while ($e.InnerException) { $e = $e.InnerException }
    return $e.Message
}

function Get-PidServicio([string]$n) {
    $w = Get-WmiObject Win32_Service -Filter ("Name='{0}'" -f $n) -ErrorAction SilentlyContinue
    if ($w) { return [int]$w.ProcessId } else { return 0 }
}

function Detener([string]$n) {
    $svc = New-Object System.ServiceProcess.ServiceController($n)
    Log "[$n] Estado actual: $($svc.Status)"
    if ($svc.Status -eq 'Stopped') { Log "[$n] Ya estaba DETENIDO."; return $true }
    Log "[$n] DETENIENDO..."
    try { if ($svc.Status -ne 'StopPending') { $svc.Stop() } } catch { Log "[$n] Aviso al pedir la detención: $(Msg $_)" }
    try {
        # ServiceController.Stop() no bloquea: aquí sí se respeta el tiempo máximo
        $svc.WaitForStatus('Stopped', $Espera)
        Log "[$n] DETENIDO correctamente."
        return $true
    } catch {
        $svc.Refresh()
        $p = Get-PidServicio $n
        if ($p -gt 0) {
            Log "[$n] No se detuvo en $TimeoutSeg s (estado $($svc.Status)). FORZANDO cierre del proceso PID $p..."
            try {
                Stop-Process -Id $p -Force -ErrorAction Stop
                Start-Sleep -Seconds 3
                $svc.Refresh()
                Log "[$n] Proceso finalizado. Estado: $($svc.Status)"
                return $true
            } catch { Log "[$n] ERROR al forzar el cierre: $(Msg $_)"; return $false }
        }
        Log "[$n] ERROR: no se detuvo. Estado: $($svc.Status)"
        return $false
    }
}

function Iniciar([string]$n) {
    $svc = New-Object System.ServiceProcess.ServiceController($n)
    if ($svc.Status -eq 'Running') { Log "[$n] Ya estaba EN EJECUCION."; return $true }
    $w = Get-WmiObject Win32_Service -Filter ("Name='{0}'" -f $n) -ErrorAction SilentlyContinue
    if ($w -and $w.StartMode -eq 'Disabled') { Log "[$n] ERROR: el servicio está DESHABILITADO."; return $false }
    Log "[$n] INICIANDO..."
    try { if ($svc.Status -ne 'StartPending') { $svc.Start() } } catch { Log "[$n] ERROR al iniciar: $(Msg $_)"; return $false }
    try {
        $svc.WaitForStatus('Running', $Espera)
        Log "[$n] INICIADO correctamente."
        return $true
    } catch {
        $svc.Refresh()
        Log "[$n] ERROR: no inició en $TimeoutSeg s. Estado: $($svc.Status)"
        return $false
    }
}

Log '==================== INICIO ===================='
Log ("Equipo: {0} | Cuenta: {1} | PowerShell {2}" -f $env:COMPUTERNAME, [Security.Principal.WindowsIdentity]::GetCurrent().Name, $PSVersionTable.PSVersion)

# ---------- servicios presentes ----------
$Presentes = @()
foreach ($n in $Servicios) {
    if (Get-Service -Name $n -ErrorAction SilentlyContinue) { $Presentes += $n }
    else { Log "[$n] NO EXISTE en este equipo (se omite)." }
}
if ($Presentes.Count -eq 0) { Log 'RESULTADO: ninguno de los servicios existe en este equipo.'; exit 2 }

# ---------- FASE 1: detener ----------
Log '---------- FASE 1: DETENIENDO ----------'
foreach ($n in $Presentes) { if (-not (Detener $n)) { $Errores++ } }
Start-Sleep -Seconds 3

# ---------- FASE 2: iniciar ----------
Log '---------- FASE 2: INICIANDO ----------'
foreach ($n in $Presentes) { if (-not (Iniciar $n)) { $Errores++ } }

# ---------- FASE 3: verificación ----------
Start-Sleep -Seconds 5
Log '---------- FASE 3: VERIFICACION FINAL ----------'
$Fallos = 0
foreach ($n in $Presentes) {
    $svc = New-Object System.ServiceProcess.ServiceController($n)
    if ($svc.Status -eq 'Running') { Log "[$n] OK - EN EJECUCION (PID $(Get-PidServicio $n))" }
    else { Log "[$n] FALLO - Estado: $($svc.Status)"; $Fallos++ }
}

Log "Log en la tienda: $LogFile"
if ($Fallos -gt 0) { Log "RESULTADO: $Fallos SERVICIO(S) NO QUEDARON EN EJECUCION."; exit 1 }
if ($Errores -gt 0) { Log "RESULTADO: SERVICIOS EN EJECUCION, PERO HUBO $Errores AVISO(S) DURANTE EL REINICIO."; exit 0 }
Log 'RESULTADO: TODOS LOS SERVICIOS REINICIADOS Y EN EJECUCION.'
exit 0
