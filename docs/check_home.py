"""Check homepage references before a release. No network or credentials needed."""
import json
import re
from pathlib import Path
from urllib.parse import unquote

root = Path(__file__).resolve().parents[1]
page = (root / "README.md").read_text()
manifest = json.loads((root / "Skills/task-island-install/release.json").read_text())
links = re.findall(r'(?:src="|href="|\]\()([^"\)]+)', page)
missing = []
for link in links:
    if link.startswith("#"):
        if not re.search(r"^## " + re.escape(unquote(link[1:])) + "$", page, re.M):
            missing.append(link)
    elif not link.startswith("https://") and not (root / unquote(link)).exists():
        missing.append(link)
for spec in manifest.values():
    base = "https://github.com/chronosiii1124-collab/task-island/releases/download/" + spec["tag"] + "/"
    if base + spec["file"] not in links or "构建 " + str(spec["build"]) not in page:
        missing.append(spec["file"])
for key in ("docs/island-demo.gif", "60 秒演示", "docs/windows-usage.png",
            "docs/windows-phone.png", "docs/first-run.png", "docs/windows-welcome.png",
            "支持哪些 AI 软件", "常见问题", "PRIVACY.md", "task-island-install.zip", "SHA256SUMS.txt"):
    if key not in page:
        missing.append(key)
if missing:
    raise SystemExit("Missing or outdated homepage content: " + ", ".join(missing))
print(f"OK: {len(links)} links and images, {len(manifest)} platform entries")
