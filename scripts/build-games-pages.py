"""Build the Games Pages site from the shared app source."""
import argparse
import hashlib
import json
import re
from pathlib import Path
import shutil

ROOT = Path(__file__).resolve().parents[1]
APP_ASSETS = (
    "achievements.js",
    "blitz.js",
    "tables.js",
    "tables.css",
    "farkle-heading.jpg",
    "farkle.js",
    "flip7.js",
    "flip7-online.js",
    "results-share.js",
    "style.css",
)
GAMES_HEAD = """<meta name="theme-color" content="#f5dc86">
<link rel="manifest" href="/manifest.webmanifest">
<link rel="apple-touch-icon" href="/icons/catio-apple-180.png">
<link rel="icon" type="image/png" sizes="192x192" href="/icons/catio-192.png">
<script src="/turn-push.js" defer></script>
<script src="/device-session.js" defer></script>
<script src="/register-pwa.js" defer></script>
"""


def build(destination):
    destination.mkdir(parents=True, exist_ok=False)
    for name in APP_ASSETS:
        shutil.copyfile(ROOT / name, destination / name)
    shutil.copytree(ROOT / "achievement-art", destination / "achievement-art")
    shutil.copytree(ROOT / "pwa", destination, dirs_exist_ok=True)

    shell = (ROOT / "index.html").read_text(encoding="utf-8")
    policy = "script-src 'self';"
    scripts = '<script src="achievements.js'
    if shell.count(policy) != 1 or shell.count(scripts) != 1:
        raise ValueError("Expected a single script directive and app script marker")
    shell = shell.replace(policy, policy + " manifest-src 'self'; worker-src 'self';")
    shell = shell.replace(scripts, GAMES_HEAD + scripts, 1)
    shell = shell.replace("connect-src https:", "connect-src 'self' https:")
    for asset in re.findall(r'(?:src|href)="([^"]+\.(?:js|css))(?:\?[^"]*)?"', shell):
        if not (destination / asset.lstrip("/")).is_file():
            raise ValueError(f"Missing referenced app asset: {asset}")
    digest = hashlib.sha256(shell.encode())
    for asset in sorted(destination.rglob("*")):
        if asset.is_file():
            digest.update(asset.relative_to(destination).as_posix().encode())
            digest.update(hashlib.sha256(asset.read_bytes()).digest())
    version = digest.hexdigest()[:12]
    shell = re.sub(r'((?:src|href)="[^"]+\.(?:js|css))(?:\?v=[^"]+)?"', rf'\1?v={version}"', shell)
    footer = f"""<footer id="app-version" data-version="{version}">
      <small>Running {version} · <span id="deployed-version" role="status">Checking deployment…</span></small>
      <button type="button" id="check-version">Check for update</button>
      <button type="button" id="apply-version" hidden>Load update</button>
    </footer>"""
    shell = shell.replace("</main>", footer + "\n</main>")
    (destination / "version.json").write_text(json.dumps({"version": version}), encoding="utf-8")
    (destination / "index.html").write_text(shell, encoding="utf-8")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("destination", type=Path, help="new directory for the Pages artifact")
    build(parser.parse_args().destination)

