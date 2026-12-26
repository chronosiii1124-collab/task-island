"""Bundle the Windows desktop pilot and its matching source. No publishing step."""
import argparse, hashlib, json, re, struct, tempfile, zipfile
from pathlib import Path
from xml.etree import ElementTree
from Tests import check_deployment

root=Path(__file__).resolve().parent
parser=argparse.ArgumentParser(description=__doc__)
parser.add_argument('--output',type=Path,default=root/'bin/Packages')
parser.add_argument('--publish',type=Path,default=root/'bin/Pilot')
options=parser.parse_args()
out=options.output.resolve()
out.mkdir(parents=True,exist_ok=True)
project=ElementTree.parse(root/'TaskIsland.csproj')
v=project.findtext('.//Version')
file_version=project.findtext('.//FileVersion')
if not v or not re.fullmatch(r'\d+\.\d+\.\d+',v):raise ValueError('Version')
base='TaskIsland-'+v+'-Windows'
if not file_version or not re.fullmatch(re.escape(v)+r'\.\d+',file_version):raise ValueError('FileVersion')
suffix='-b'+file_version.rsplit('.',1)[1]
app,src=base+'-x64'+suffix,base+'-Source'+suffix

def require(condition,detail):
    if not condition: raise ValueError(detail)

# Refuse mixed-version bundles: a stale wake event can hand a launch to the previous version.
desktop=(root/'DesktopSupport.cs').read_text(encoding='utf-8')
require(f'const string Build="{file_version}"' in desktop,'Desktop version mismatch')
require("""LWQ_TaskIsland_Show_b"+Build.Split('.')[^1]""" in desktop,'Wake event must follow build number')
build_number=file_version.rsplit('.',1)[1]
require(f'构建 {build_number}。' in (root/'Island.cs').read_text(encoding='utf-8'),'Conflict message version mismatch')
require(f'{v} ({build_number})' in (root/'Options.cs').read_text(encoding='utf-8'),'Settings version mismatch')
require(f'{v} · 构建 {build_number}' in (root/'使用说明.txt').read_text(encoding='utf-8'),'Instructions version mismatch')

def audit(f):
    require(f.is_file() and not f.is_symlink(),f.name)
    data=f.read_bytes()
    require(not re.search(rb'ntfy\.sh/[a-zA-Z0-9_-]{12,}',data),f.name)
    for word in ['/'+'Users/', '/private/'+'var/folders/',  '-----BEGIN '+'PRIVATE KEY-----']:
        for enc in ['utf-8','utf-16le']:
            require(word.encode(enc) not in data,f.name)
    require(not re.search(rb'(?:SPT_|UID_|ghp_|github_pat_|pet-|sk-)[\w-]{15,}|api\.day\.app/[a-zA-Z0-9_-]{12,}',data),f.name)

def save(label,files,stage):
    path=stage/(label+'.zip')
    with zipfile.ZipFile(path,'w',compression=zipfile.ZIP_DEFLATED,compresslevel=6) as z:
        for key,f in sorted(files.items()):
            audit(f)
            z.write(f,label+'/'+key)
    with zipfile.ZipFile(path) as z:
        require(z.testzip() is None and len(z.namelist())==len(files),label)
        for key,f in files.items():require(z.read(label+'/'+key)==f.read_bytes(),key)
    print(label, len(files), 'verified files')
    return hashlib.sha256(path.read_bytes()).hexdigest()+'  '+path.name+'\n'

exe=options.publish/'TaskIsland.exe'
data=exe.read_bytes()
pe=struct.unpack_from('<I',data,60)[0]
require(data[:2]==b'MZ' and data[pe:pe+6]==b'PE\0\0\x64\x86' and struct.unpack_from('<H',data,pe+92)[0]==2,'Windows x64 GUI')
require(len(data)>40000000 and all(s.encode('utf-16le') in data for s in (file_version,'LWQ','任务岛')),'pilot identity')
binary={'TaskIsland.exe':exe,'使用说明.txt':root/'使用说明.txt'}
assets=json.loads((root/'obj/project.assets.json').read_bytes())
packs=next(iter(assets['project']['frameworks'].values()))['downloadDependencies']
for pack in packs:
    name=pack['name'].lower()
    if name not in ('microsoft.netcore.app.runtime.win-x64','microsoft.windowsdesktop.app.runtime.win-x64'):continue
    version=pack['version'].strip('[]').split(',')[0]
    folder=next(Path(p)/name/version for p in assets['packageFolders'] if (Path(p)/name/version).is_dir())
    if name=='microsoft.windowsdesktop.app.runtime.win-x64':
        native=folder/'runtimes/win-x64/native'
        require({f.name for f in native.glob('*.dll')}==check_deployment.NATIVE,'Review the WPF runtime dependencies')
        for dll in check_deployment.NATIVE:
            published=options.publish/dll
            if not published.exists() and not published.is_symlink():published.write_bytes((native/dll).read_bytes())
            require(published.read_bytes()==(native/dll).read_bytes(),'Runtime dependency mismatch: '+dll)
            binary[dll]=published
    for f in folder.iterdir():
        if f.name.lower().startswith(('license','third-party-notices')):
            binary['Licenses/'+name+'-'+f.name]=f
check_deployment.check(data,options.publish)
require(check_deployment.NATIVE<=binary.keys(),'missing desktop runtime')
require(sum(k.startswith('Licenses/') for k in binary)>=3,'runtime licenses')
source={f:root/f for f in ('README.md','SettingsTheme.xaml','使用说明.txt','TaskIsland.csproj','TaskIsland.ico','Shared/detection.json','Tests/Checks.csproj','Tests/run.py','Tests/check_deployment.py','pack.py')}
source['Shared/replay.jsonl']=root/'Shared/replay.jsonl'
for name in ['build.py','Build.cmd','.gitignore','验收.md']:source[name]=root/name
for folder in (root,root/'Engine',root/'Tests'):
    for f in folder.glob('*.cs'):source[f.relative_to(root).as_posix()]=f
binary['Check.cmd']=source['Check.cmd']=root/'Check.cmd'
for lib in ('QRCoder','ZstdSharp'):
    key=lib+'-LICENSE.txt'
    source[key]=root/key
    binary['Licenses/'+key]=root/key
require(all(f.stat().st_mtime_ns<=exe.stat().st_mtime_ns for key,f in source.items()
            if not key.startswith('Tests/') and f.suffix in ('.cs','.csproj','.ico','.json','.xaml')), 'Rebuild the application before packaging')
# Keep a failed audit from replacing a previously verified package with a partial ZIP.
with tempfile.TemporaryDirectory(dir=out) as work:
    stage=Path(work)
    sums=save(app,binary,stage)+save(src,source,stage)
    (stage/'SHA256SUMS.txt').write_bytes(sums.encode('ascii'))
    for item in (app+'.zip',src+'.zip','SHA256SUMS.txt'):
        (stage/item).replace(out/item)
