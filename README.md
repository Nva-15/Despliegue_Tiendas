# Despliegue en Tiendas

Web estática (GitHub Pages) + **agente local** para ejecutar comandos o scripts, copiar archivos
y depurar `D:\Despliegues` en las tiendas de un listado Excel, viendo el avance en vivo.

Web: https://nva-15.github.io/Despliegue_Tiendas/

## Cómo funciona
```
Web (navegador)  --▶ Ejecutar-->  Agente.ps1 (su PC con VPN, localhost:8765)  --SMB-->  Tiendas
       ^------------------ progreso en vivo -------------------'
```
La web no puede llegar a la red de tiendas por sí sola: el **agente** corre en el PC con VPN,
recibe la orden de la web y la ejecuta en las tiendas marcadas.

## Primera vez
1. Desde la web, en *Agente local*, descargar `Agente.ps1` e `Iniciar-Agente.cmd` en la misma carpeta.
2. Doble clic en `Iniciar-Agente.cmd`. Pide la contraseña de `.\administrador` (preferida) y de `.\caja`
   y las guarda **cifradas con Windows (DPAPI)** solo para su usuario, en `%LOCALAPPDATA%\DespliegueTiendas`.
3. Copiar el **código de vinculación** que muestra el agente y pegarlo en la web (*Vincular*).
   Si el navegador pregunta por acceso a la red local, pulsar *Permitir*.

### Varias credenciales
El agente guarda una **lista** de credenciales y las prueba en orden hasta que una funcione.
Útil cuando algunas tiendas tienen distinta contraseña de administrador.
Para administrarlas: **Gestionar-Credenciales.cmd** (o `Iniciar-Agente.cmd -CambiarCredenciales`),
menú para Agregar / Borrar / Terminar. Se guardan cifradas con DPAPI en `%LOCALAPPDATA%\DespliegueTiendas\cred`.

## Uso diario
1. Abrir el agente (`Iniciar-Agente.cmd`) y la web.
2. Importar el Excel (una hoja por marca; columnas `Tienda` e `IP`; opcionales `Status Final`, `Observaciones`).
3. Seleccionar tiendas por marca o una a una (Simphony, cerradas y "no dejan manipular" excluidas por defecto).
4. Elegir la acción y pulsar **▶ Ejecutar**. La web pasa a *Progreso*: estado por tienda,
   % de copia, salida en vivo del script, y al final *Descargar informe (.xlsx)*.

| Acción | Detalle |
|---|---|
| Ejecutar | Archivo `.bat`/`.ps1` o comando escrito (CMD / PowerShell). Lo que imprime el script se ve en vivo. |
| Copiar archivo | `.zip`/`.rar` a `D:\Despliegues\<fecha>\` (o `D:\`), con % de avance y verificación de tamaño/hash. |
| Depurar | Borra en `D:\Despliegues` lo que tenga más de N días (modo simulación disponible). |

Códigos de salida de los scripts: `exit 0` Completado · `exit 2` No aplica · otro valor Falló.
Escriba en el script mensajes como `Write-Output "Deteniendo servicio..."`: aparecen en el detalle mientras corre.

## Scripts de ejemplo
`scripts/Reiniciar_Servicios_Tiendas.ps1`: reinicia APILocalService, ASSA_Comanda y ASSA_Sovos con tiempo
máximo por servicio (si un servicio no se detiene, fuerza el cierre de su proceso), sin preguntas y
compatible con PowerShell 2.0+. Códigos: 0 OK, 1 error, 2 ningún servicio existe.

## Seguridad
- El agente escucha solo en `localhost` (no accesible desde la red).
- Solo acepta órdenes de `https://nva-15.github.io` y con el código de vinculación.
- Ninguna contraseña se guarda en la web ni en este repositorio.

## Requisitos en las tiendas
Puerto 445 (SMB) y recurso `D$` accesibles. Para ejecutar scripts (método por defecto) se crea un
servicio temporal por SMB (como PsExec): corre como SYSTEM y se borra al terminar.
Métodos de ejecución (Opciones de ejecución → Método):
- **Tarea programada** (recomendado con antivirus EDR): crea una tarea que corre el script localmente en la
  tienda como SYSTEM, sin ventana. Al ser ejecución local, los EDR como SentinelOne la toleran mejor que el
  servicio remoto. Igual lee de vuelta el log y el código de salida para la trazabilidad.
- **Servicio temporal por SMB** (como PsExec): algunos EDR lo bloquean como actividad remota.
- **WinRM**: requiere WinRM habilitado (puerto 5985) y la IP en TrustedHosts.
En los tres, el script corre como SYSTEM y sin ventana en la tienda.

## Sin agente
En *3. Ejecutar → Sin agente* se puede descargar un ejecutor `.ps1` autónomo y correrlo a mano.

## Desarrollo
Fuentes en `src/` (`index.html`, `agente.ps1`, `ejecutor.ps1`, `worker.ps1` compartido).
Regenerar `index.html`, `Agente.ps1` e `Iniciar-Agente.cmd` con `python3 build.py` (no editarlos a mano).
Incluye SheetJS 0.18.5 (Apache-2.0, `vendor/LICENSE`).
