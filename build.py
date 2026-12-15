"""Genera los archivos publicados en GitHub Pages:
   index.html          web (un solo archivo, funciona sin internet)
   Agente.ps1          agente local que ejecuta las órdenes de la web
   Iniciar-Agente.cmd  lanzador del agente (doble clic)
No editar esos archivos a mano: las fuentes están en src/.
"""
import base64, datetime, pathlib

root = pathlib.Path(__file__).parent
src = root / 'src'
version = datetime.datetime.now().strftime('%Y.%m.%d.%H%M')

worker = (src / 'worker.ps1').read_text(encoding='utf-8')

def ps(nombre):
    txt = (src / nombre).read_text(encoding='utf-8')
    assert '#__WORKER__' in txt, nombre
    txt = txt.replace('#__WORKER__', worker, 1).replace('__VERSION__', version)
    return txt.replace('\r\n', '\n').replace('\n', '\r\n')

# ejecutor .ps1 (se incrusta en la web)
ejecutor = ps('ejecutor.ps1').encode('utf-8')

# script de despliegue de componentes (se incrusta en la web para el "despliegue automático")
deploy = b'\xef\xbb\xbf' + (root / 'scripts/Desplegar_PixelPOS.ps1').read_text(encoding='utf-8-sig').replace('\r\n', '\n').replace('\n', '\r\n').encode('utf-8')

html = (src / 'index.html').read_text(encoding='utf-8')
lib = (root / 'vendor/xlsx.full.min.js').read_text(encoding='utf-8').replace('</script', '<\\/script')
html = (html.replace('/*XLSX_LIB*/', lib, 1)
            .replace('/*EJECUTOR_B64*/', base64.b64encode(ejecutor).decode(), 1)
            .replace('/*DEPLOY_B64*/', base64.b64encode(deploy).decode(), 1)
            .replace('__VERSION__', version))
(root / 'index.html').write_text(html, encoding='utf-8')

# agente: UTF-8 con BOM y CRLF para Windows PowerShell 5.1
(root / 'Agente.ps1').write_bytes(b'\xef\xbb\xbf' + ps('agente.ps1').encode('utf-8'))
(root / 'Iniciar-Agente.cmd').write_bytes(
    b'@echo off\r\n'
    b'title Agente Despliegue Tiendas\r\n'
    b'powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0Agente.ps1" %*\r\n'
    b'if errorlevel 1 pause\r\n')
(root / 'Gestionar-Credenciales.cmd').write_bytes(
    b'@echo off\r\n'
    b'title Gestionar credenciales - Despliegue Tiendas\r\n'
    b'powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0Agente.ps1" -CambiarCredenciales %*\r\n'
    b'if errorlevel 1 pause\r\n')

for f in ('index.html', 'Agente.ps1', 'Iniciar-Agente.cmd', 'Gestionar-Credenciales.cmd'):
    print(f, (root / f).stat().st_size, 'bytes')
