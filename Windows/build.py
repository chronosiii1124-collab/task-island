"""Build, check and package the Windows desktop application."""
import os, subprocess, sys
from pathlib import Path
os.chdir(Path(__file__).resolve().parent)
def run(*args, **opts):
    subprocess.run(args, check=True, **opts)
run(sys.executable, 'Tests/run.py')
run('dotnet','publish','TaskIsland.csproj','-c','Release','-o','bin/Pilot','-p:UseSharedCompilation=false')
run(sys.executable,'pack.py')
if os.name == 'nt':
    env=os.environ.copy()
    env.pop('DOTNET_BUNDLE_EXTRACT_BASE_DIR',None)
    program = str(Path('bin/Pilot/TaskIsland.exe').resolve())
    run(program,'--startup-check',env=env,timeout=30)
    review = Path('bin/Review').resolve()
    review.mkdir(parents=True, exist_ok=True)
    run(program,'--settings-review',env=env,cwd=review,timeout=90)
    print('WPF review:', review)
else:
    print('Windows desktop startup check pending')

print(Path('bin/Packages').resolve())
