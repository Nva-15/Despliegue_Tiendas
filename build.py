"""Genera index.html: un solo archivo, funciona sin internet."""
import base64, pathlib
root = pathlib.Path(__file__).parent
html = (root / 'src/index.html').read_text(encoding='utf-8')
lib = (root / 'vendor/xlsx.full.min.js').read_text(encoding='utf-8').replace('</script', '<\\/script')
ps = (root / 'src/ejecutor.ps1').read_bytes()
html = html.replace('/*XLSX_LIB*/', lib, 1).replace('/*EJECUTOR_B64*/', base64.b64encode(ps).decode(), 1)
out = root / 'index.html'
out.parent.mkdir(exist_ok=True)
out.write_text(html, encoding='utf-8')
print(out, out.stat().st_size, 'bytes')
