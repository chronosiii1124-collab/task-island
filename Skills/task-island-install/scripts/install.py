"""Task Island preview. Run locally on the target machine with Python 3.9+."""
import argparse
import hashlib
import json
import os
import mmap
import platform
import shutil
import struct
import subprocess
import sys
import tempfile
import urllib.request
import zipfile
from pathlib import Path

BASE = "https://github.com/chronosiii1124-collab/task-island/releases/download/"
ROOT = Path(__file__).resolve().parent.parent

def select(system, arch, mac_version):
    if system == "Darwin" and arch.lower() in ("arm64", "x86_64") and int(mac_version.split(".")[0]) >= 14:
        return "macOS"
    if system == "Windows" and arch.lower() in ("amd64", "x86_64"):
        return "Windows"
    raise SystemExit("Unsupported target. Requires macOS 14+ (Apple silicon / Intel) or Windows x64.")

def target():
    arch = platform.machine()
    if sys.platform == "win32":
        import ctypes
        raw = ctypes.create_string_buffer(64)
        ctypes.windll.kernel32.GetNativeSystemInfo(ctypes.byref(raw))
        arch = {9:"AMD64", 12:"ARM64"}.get(struct.unpack_from("<H", raw.raw)[0], "unsupported")
    return select(platform.system(), arch, platform.mac_ver()[0])

def download(spec, path):
    url = BASE + spec["tag"] + "/" + spec["file"]
    with urllib.request.urlopen(url, timeout=90) as stream, path.open("xb") as f:
        if not stream.geturl().startswith("https://"):
            raise SystemExit("Insecure redirect")
        shutil.copyfileobj(stream,f)
    with path.open("rb") as f:
        digest=hashlib.sha256()
        for chunk in iter(lambda:f.read(1048576), b""):
            digest.update(chunk)
    if digest.hexdigest()!=spec["sha256"]:
        raise SystemExit("SHA-256 mismatch")
    print("SHA-256 OK",digest.hexdigest())

def main():
    parser=argparse.ArgumentParser()
    parser.add_argument("action", choices=["check","verify","install"])
    action=parser.parse_args().action
    system=target()
    spec=json.loads((ROOT/"release.json").read_text(encoding="utf-8"))[system]
    mac=system=="macOS"
    dest=(Path.home()/"Applications"/"任务岛.app" if mac else
          Path(os.environ["LOCALAPPDATA"])/"Programs"/"TaskIsland"/spec["version"])
    locations=[dest]
    if mac:
        locations.append(Path("/Applications/任务岛.app"))
    existing=[path for path in locations if path.exists() or path.is_symlink()]
    print(system,spec["file"],"build",spec["build"])
    if existing:
        for path in existing: print("Existing installation:",path)
    else:
        print("Target:",dest)
    if not mac and dest.parent.is_dir():
        for other in sorted(dest.parent.glob("*/TaskIsland.exe")):
            if other.parent!=dest: print("Other installation retained:",other.parent)
    if action=="check":return
    if action=="install":
        if existing:
            raise SystemExit("Existing installation retained. Inspect it before upgrading.")
        dest.parent.mkdir(parents=True,exist_ok=True)
    with tempfile.TemporaryDirectory(dir=dest.parent if action=="install" else None) as tmp:
        work=Path(tmp)
        path=work/spec["file"]
        download(spec,path)
        if mac:
            subprocess.run(["/usr/bin/ditto","-x","-k",path,work],check=True)
            app=work/"任务岛.app"
            import plistlib
            with (app/"Contents/Info.plist").open("rb") as f: info=plistlib.load(f)
            if (info.get("CFBundleIdentifier")!="local.taskisland.mac.pilot" or
                info.get("CFBundleShortVersionString")!=spec["version"] or
                info.get("CFBundleVersion")!=str(spec["build"])):
                raise SystemExit("Wrong application")
            subprocess.run(["/usr/bin/codesign","--verify","--deep","--strict",app],check=True)
            if set(subprocess.check_output(["/usr/bin/lipo","-archs",app/"Contents/MacOS/TaskIsland"],text=True).split())!={"arm64","x86_64"}:raise SystemExit("Not universal")
            if action=="install":
                os.setxattr(app,"com.apple.quarantine",b"0081;%x;TaskIslandInstaller;" % int(__import__("time").time()))
        else:
            with zipfile.ZipFile(path) as z:
                if z.testzip():raise SystemExit("Invalid ZIP")
                z.extractall(work)
            app=work/path.stem
            exe=app/"TaskIsland.exe"
            required={"D3DCompiler_47_cor3.dll","PenImc_cor3.dll","PresentationNative_cor3.dll",
                      "vcruntime140_cor3.dll","wpfgfx_cor3.dll"}
            if {p.name for p in app.glob("*.dll")}!=required:raise SystemExit("Wrong runtime DLLs")
            with exe.open("rb") as f:
                f.seek(60)
                f.seek(struct.unpack("<I",f.read(4))[0])
                if f.read(6)!=b"PE\0\0\x64\x86":raise SystemExit("Not x64")
                version=(spec["version"]+"."+str(spec["build"])).encode("utf-16le")
                with mmap.mmap(f.fileno(),0,access=mmap.ACCESS_READ) as binary:
                    if binary.find(version)<0:raise SystemExit("Wrong Windows build")
            if action=="install":
                for entry in app.rglob("*"):
                    if entry.is_file():
                        with open(str(entry)+":Zone.Identifier","wb") as zone:
                            zone.write(b"[ZoneTransfer]\r\nZoneId=3\r\n")
        if action=="install":
            if dest.exists() or dest.is_symlink():raise SystemExit("Destination exists")
            app.rename(dest)
            print("Installed files:",dest,"Launch via Finder or Explorer. OS approval may be required.")
            if mac and subprocess.run(["/usr/sbin/spctl","--assess","--type","execute",dest]).returncode:
                raise SystemExit("Files installed. Gatekeeper did not approve this preview. Do not bypass system policy.")
        else:print("Verified package only. No installation or launch.")
if __name__=="__main__":main()
