"""Publish one verified static tree, never the web server or its configuration."""
from contextlib import contextmanager
from pathlib import Path
import hashlib
import os
import re
import shutil
import subprocess
import sys
import time
import urllib.request

APP = "clocks"
HOST = "clocks.hihongrun.com"
PROD = Path("/data/prod") / APP
LIVE = PROD
CWD = PROD
SCRIPT = PROD / "start.sh"
PROTECTED = []
EXTRA_LOCK = None
PORT = 443
PREVIEW = 32112
RESTART = False
ENTRY = "index.html"
INITIAL = "9a79b2a154217863e3bd44fa7febbc6978a8f9e065c422dd343c2d5f16404862"
CACHE = ()
NODE = None


def require(ok, message):
    if not ok:
        raise RuntimeError(message)


def version(path):
    return hashlib.sha256((path / ENTRY).read_bytes()).hexdigest()


def layout():
    if LIVE != PROD:
        require(LIVE.is_symlink() and LIVE.resolve(strict=True).parent == PROD / "releases",
                "unexpected active link")
    else:
        require(not LIVE.is_symlink() and LIVE.resolve(strict=True) == LIVE, "unexpected site root")


def incoming(d, sha, package, checksum):
    from build_only import fingerprint
    root = d.parent / ("ui-ops-" + sha[:9]) / "artifact"
    require(package == root and root.resolve(strict=True) == root and root.is_dir()
            and root.stat().st_uid == 0 and checksum and fingerprint(root) == checksum,
            "use a private, digest-checked local build")
    return root


def stage(d, sha, package, checksum):
    root = incoming(d, sha, package, checksum)
    files = list(root.rglob("*"))
    require(not any(p.is_symlink() or not (p.is_dir() or p.is_file()) for p in files), "invalid tree")
    require((root / ENTRY).is_file() and (root / "assets").is_dir(), "missing site entry or assets")
    for item in files:
        rel = item.relative_to(root)
        require(all(re.fullmatch(r"[a-zA-Z0-9_][a-zA-Z0-9_.-]*", n) for n in rel.parts), "invalid asset path")
        if item.is_file():
            require(item.suffix.lower() in {".html", ".js", ".css", ".jpg", ".png", ".svg", ".webp", ".woff2", ".ico"},
                    "non-public file")
    require({f.relative_to(root) for f in root.rglob("*.html")} ==
            {f.relative_to(LIVE) for f in LIVE.rglob("*.html")}, "entry set changed")
    out = PROD / "releases" / ("ui-" + sha) if LIVE.is_symlink() else d / "standby"
    require(not os.path.lexists(out), "slot already exists")
    shutil.copytree(root, out)
    out.chmod(0o755)
    for item in out.rglob("*"):
        item.chmod(0o755 if item.is_dir() else 0o644)
    # Keep already loaded pages working across the exchange.
    for asset in (LIVE / "assets").rglob("*"):
        require(not asset.is_symlink(), "unexpected asset link")
        if not asset.is_file():
            continue
        target = out / asset.relative_to(LIVE)
        if target.exists():
            require(asset.read_bytes() == target.read_bytes(), "hashed asset collision")
        else:
            target.parent.mkdir(parents=True, exist_ok=True)
            target.parent.chmod(0o755)
            shutil.copy2(asset, target)
    for f in out.rglob("*.html"):
        for name in re.findall(r'''(?:src|href)=["']/((?:assets/)[^"'?]+)''', f.read_text()):
            require(".." not in name and (out / name).is_file(), "missing referenced asset")
    if LIVE.is_symlink():
        (d / "standby").symlink_to(out, target_is_directory=True)


def ready(port, path, build):
    require(version(path) == build, "entry mismatch")
    if port == 443:
        data = subprocess.check_output(["curl", "--noproxy", "*", "--max-time", "12", "-fsS",
                                        "--resolve", HOST + ":443:127.0.0.1", "https://" + HOST + "/"])
        require(hashlib.sha256(data).hexdigest() == build, "wrong HTTPS version")
        return
    client = urllib.request.build_opener(urllib.request.ProxyHandler({}))
    for _ in range(24):
        try:
            with client.open(f"http://127.0.0.1:{port}/{ENTRY}", timeout=3) as response:
                if hashlib.sha256(response.read()).hexdigest() == build:
                    return
        except OSError:
            pass
        time.sleep(.35)
    raise RuntimeError("wrong static version")


@contextmanager
def preview(path, build):
    proc = subprocess.Popen([sys.executable, "-IB", "-m", "http.server", str(PREVIEW), "--bind", "127.0.0.1"],
                            cwd=path.resolve(), stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    try:
        ready(PREVIEW, path, build)
        require(proc.poll() is None, "preview terminated")
        yield
    finally:
        proc.terminate()
        proc.wait(timeout=10)
