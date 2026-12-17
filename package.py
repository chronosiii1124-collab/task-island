# Copyright (C) 2026 LWQ
# SPDX-License-Identifier: GPL-3.0-only
"""Prepare only the local pilot DMG contents. There is no installation or upload step."""
import hashlib
import os
from pathlib import Path
import plistlib
import re
import shutil
import subprocess
import sys
import unicodedata
import tempfile

if not __debug__ or sys.version_info < (3,9):
    raise SystemExit("Use Python 3.9+ without -O to run all packaging checks.")

root = Path(__file__).resolve().parent
app = root / ".build" / "任务岛.app"
files = {
    "Contents/Info.plist", "Contents/MacOS/TaskIsland",
    "Contents/Resources/BarkStore.png", "Contents/Resources/detection.json", "Contents/Resources/TaskIsland.icns",
    "Contents/Resources/LICENSE", "Contents/Resources/使用说明.txt", "Contents/_CodeSignature/CodeResources",
}
mount_files = {"LICENSE", "任务岛.app", "Applications", "安装与隐私说明.txt"}
digest = lambda p: hashlib.sha256(p.read_bytes()).hexdigest()
names = lambda paths: {unicodedata.normalize("NFC",str(p)) for p in paths}

def verify(bundle):
    assert not bundle.is_symlink()
    assert all(not f.is_symlink() for f in bundle.rglob("*"))
    assert names(f.relative_to(bundle) for f in bundle.rglob("*") if f.is_file()) == files
    for rel in files:
        path = bundle / rel
        assert digest(path) == digest(app/rel)
        b = path.read_bytes()
        # Reject local paths, subscription addresses, alternate transports and private keys.
        for word in ["/Users/", "/private/var/folders/", "/private/tmp/",
                     "local.taskpet.mac", "ntfy.sh", "wxpusher.zjiecode.com", "NWListener",
                     "BEGIN PRIVATE KEY", "BEGIN RSA PRIVATE KEY", "LEDGER.md", "STATUS.md"]:
            assert all(word.encode(enc) not in b for enc in ("utf-8","utf-16le")), rel
        assert not re.search(rb"(?:SPT_|UID_|ghp_|github_pat_|pet-|sk-)[a-zA-Z0-9_-]{15,}|https?://api[.]day[.]app/[a-zA-Z0-9_-]{12,}", b), rel
    data = plistlib.loads((bundle/"Contents/Info.plist").read_bytes())
    assert data["CFBundleIdentifier"] == "local.taskisland.mac.pilot"
    assert data["CFBundleDisplayName"] == "任务岛" and "LWQ" in data["NSHumanReadableCopyright"]
    assert data["CFBundleVersion"]=="41" and data["CFBundleShortVersionString"]=="2.3.7"
    assert digest(bundle/"Contents/Resources/BarkStore.png")==digest(root/"Resources/BarkStore.png")
    assert digest(bundle/"Contents/Resources/LICENSE")==digest(root/"LICENSE")
    file = bundle/"Contents/MacOS/TaskIsland"
    assert os.access(file,os.X_OK)
    assert set(subprocess.check_output(["lipo","-archs",file],text=True).split()) == {"arm64","x86_64"}
    subprocess.run(["codesign","--verify","--deep","--strict",bundle],check=True)
    print("PASS · 8 files, SHA-256, pilot identity, LWQ, signature integrity, both architectures and content filters")

def verify_volume(folder):
    ignored = {".fseventsd", ".Trashes", ".Spotlight-V100", ".DS_Store", ".VolumeIcon.icns"} if os.path.ismount(folder) else set()
    assert names(f.name for f in folder.iterdir() if f.name not in ignored) == mount_files
    assert (folder/"Applications").is_symlink() and os.readlink(folder/"Applications") == "/Applications"
    assert digest(folder/"安装与隐私说明.txt") == digest(root/"使用说明.txt")
    assert digest(folder/"LICENSE") == digest(root/"LICENSE")
    verify(folder/"任务岛.app")
    print("PASS · drag target and exact instruction file")

if __name__ == "__main__":
    if len(sys.argv)==2:
        verify_volume(Path(sys.argv[1]))
    else:
        verify(app)
        out = Path(tempfile.mkdtemp(prefix="DragInstall.",dir=root/".build"))
        dest = out/"任务岛.app"
        assert not dest.is_symlink()
        for rel in sorted(files):
            path=dest/rel
            path.parent.mkdir(parents=True,exist_ok=True)
            assert not path.is_symlink() and path.resolve().is_relative_to(out.resolve())
            shutil.copyfile(app/rel,path)
            path.chmod(0o755 if "/MacOS/" in rel else 0o644)
        link=out/"Applications"
        if not link.is_symlink():
            link.symlink_to("/Applications",target_is_directory=True)
        note=out/"安装与隐私说明.txt"
        assert not note.is_symlink()
        shutil.copyfile(root/"使用说明.txt", note)
        shutil.copyfile(root/"LICENSE", out/"LICENSE")
        verify_volume(out)
        print(out)
