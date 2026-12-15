# Despliegue en Tiendas

Web estática (un solo archivo `index.html`, funciona sin internet y en GitHub Pages) que
prepara un ejecutor PowerShell para correr scripts, copiar archivos o depurar `D:\Despliegues`
en las tiendas de un listado Excel.

## Uso
1. Abrir la web publicada en GitHub Pages, o `index.html` local, en Edge o Chrome.
2. Importar el Excel (una hoja por marca, columnas `Tienda` e `IP`; opcionales `Status Final`, `Observaciones`).
3. Seleccionar tiendas por marca o una a una (Simphony, cerradas y "no dejan manipular" se excluyen por defecto).
4. Elegir la acción y pulsar **Generar ejecutor** → se descarga `Ejecutar_....ps1`.
5. En un PC de la red, en la carpeta del ejecutor (y del .zip/.rar si se copia):
   `powershell -ExecutionPolicy Bypass -File .\Ejecutar_....ps1`
6. En la pestaña **Progreso**: *Vigilar carpeta* (en vivo) o *Cargar resultado .json*; luego *Descargar informe (.xlsx)*.

## Requisitos en las tiendas
- Puerto 445 (SMB) y recurso administrativo `D$` accesibles con las credenciales.
- Ejecutar script: método SMB crea un servicio temporal (como PsExec, corre como SYSTEM y se borra al terminar);
  método WinRM requiere WinRM habilitado y la IP en TrustedHosts del PC que ejecuta.

## Códigos de salida de los scripts
`exit 0` Completado · `exit 2` No aplica · otro valor Falló.

## Desarrollo
Fuentes en `src/` (`index.html`, `ejecutor.ps1`). Regenerar `index.html` con `python3 build.py` (no editar `index.html` a mano).

> No se suben listados Excel ni resultados: ver `.gitignore`. El Excel se importa en el navegador y no sale del equipo.
Incluye SheetJS 0.18.5 (Apache-2.0, `vendor/LICENSE`).
