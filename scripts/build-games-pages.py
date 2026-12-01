"""Build the Games Pages site from the shared app source."""
import argparse
from pathlib import Path
import shutil

ROOT = Path(__file__).resolve().parents[1]
APP_ASSETS = (
    "achievements.js",
    "blitz.js",
    "farkle-heading.jpg",
    "farkle.js",
    "results-share.js",
    "style.css",
)
GAMES_HEAD = """<meta name="theme-color" content="#f5dc86">
<link rel="manifest" href="/manifest.webmanifest">
<link rel="apple-touch-icon" href="/icons/catio-apple-180.png">
<link rel="icon" type="image/png" sizes="192x192" href="/icons/catio-192.png">
<script src="/register-pwa.js" defer></script>
"""


def build(destination):
    destination.mkdir(parents=True, exist_ok=False)
    for name in APP_ASSETS:
        shutil.copyfile(ROOT / name, destination / name)
    shutil.copytree(ROOT / "pwa", destination, dirs_exist_ok=True)

    shell = (ROOT / "index.html").read_text(encoding="utf-8")
    policy = "script-src 'self';"
    if shell.count(policy) != 1 or shell.count("</head>") != 1:
        raise ValueError("Expected a single script directive and closing head tag")
    shell = shell.replace(policy, policy + " manifest-src 'self'; worker-src 'self';")
    shell = shell.replace("</head>", GAMES_HEAD + "</head>")
    (destination / "index.html").write_text(shell, encoding="utf-8")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("destination", type=Path, help="new directory for the Pages artifact")
    build(parser.parse_args().destination)
