"""Genera el ZIP descargable sin dependencias, credenciales ni datos locales."""
from pathlib import Path
from zipfile import ZipFile, ZIP_DEFLATED
root = Path(__file__).resolve().parent.parent
out = root / 'public/proyecto-react-supabase.zip'
files = [root / name for name in ('package.json','package-lock.json','index.html','vite.config.js','README.md','.gitignore','.env.example')]
for folder in ('src','tests','scripts','public/supabase'):
    files.extend(p for p in (root / folder).rglob('*') if p.is_file())
with ZipFile(out, 'w', ZIP_DEFLATED) as archive:
    for file in files:
        archive.write(file, file.relative_to(root))
print(f'ZIP actualizado: {len(files)} archivos')
