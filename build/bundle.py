"""Build a portable XFileConverter bundle for this machine's platform.

    uv run --no-project -p 3.13 python -I build/bundle.py [--out dist] [--registry URL]

Needs uv on the PATH (the folder gets its own copy, then the version the registry's runtime.toml
names). Steps:

1. Download xfc-core and xfc-manager (latest stable release in the registry index, sha256 checked).
2. ``python -m xfc_manager init`` into ``<work>/XFileConverter``: the Python runtime, core,
   manager, the default modules with their environments, uv and (Windows) the launcher stub.
3. Remove what belongs to this build only: caches, logs, instance and lock files.
4. Add ``README.txt`` and ``THIRD-PARTY-NOTICES.txt``.
5. Pack ``<out>/xfileconverter-<platform>.tar.gz`` (``.zip`` on Windows) with a top folder
   ``XFileConverter/``.
6. Write ``<out>/modules.tsv``: the modules the installers offer besides the default ones (the
   same on every platform; each line names its platforms).

Standard library only. See xfc-docs ``design/distribution.md`` (P10).
"""

from __future__ import annotations

import argparse
import hashlib
import io
import json
import os
import platform
import re
import shutil
import stat
import subprocess
import sys
import tarfile
import tempfile
import time
import urllib.request
import zipfile
from pathlib import Path

INDEX = "https://xfileconverter.github.io/xfc-registry/index.json"
DOCS = "https://xfileconverter.github.io/xfc-docs/"
TOP = "XFileConverter"
WINDOWS = sys.platform == "win32"
SHIM = (
    "import sys;sys.path[0:0]=[sys.argv.pop(1),sys.argv.pop(1)];"
    "from xfc_manager.__main__ import main;sys.exit(main())"
)
# build leftovers, relative to the folder; directories are emptied, files deleted
DROP_DIRS = ("cache", "logs", "state/instances", "state/restart", "state/index-cache")
DROP_FILES = ("state/manager.lock",)
# the installers offer these kinds; formats and libraries come along as requirements
OFFERED_KINDS = ("converter", "entrypoint")


def platform_name() -> str:
    system = {"linux": "linux", "darwin": "macos", "win32": "windows"}[sys.platform]
    machine = platform.machine().lower()
    arch = {"amd64": "x86_64", "x86_64": "x86_64", "arm64": "aarch64", "aarch64": "aarch64"}[
        machine
    ]
    return f"{system}-{arch}"


def fetch(url: str) -> bytes:
    for attempt in range(4):
        try:
            req = urllib.request.Request(url, headers={"User-Agent": "xfc-distribution-build"})
            with urllib.request.urlopen(req, timeout=120) as r:
                return r.read()
        except OSError as e:
            if attempt == 3:
                raise SystemExit(f"can't download {url}: {e}") from e
            time.sleep(5 * (attempt + 1))
    raise AssertionError


_VERSION = re.compile(r"v?(\d+(?:\.\d+)*)(?:(a|b|rc)(\d+))?")
_PRE = {"a": 0, "b": 1, "rc": 2}


def version_key(version: str) -> tuple:
    """Sort key for the versions modules use (X.Y.Z, X.Y.ZrcN; aN and bN too): a release after
    its pre-releases. A version this can't read sorts before all others."""
    m = _VERSION.fullmatch(version.strip())
    if not m:
        return (0, ())
    release = [int(n) for n in m[1].split(".")]
    while len(release) > 1 and release[-1] == 0:  # 1.0 == 1.0.0
        release.pop()
    pre = (_PRE[m[2]], int(m[3])) if m[2] else (3, 0)
    return (1, tuple(release), pre)


def latest_stable(index: dict, mid: str) -> dict:
    """The highest stable release: the index lists releases by date, and a fix for an older
    version can be published after a newer one."""
    stable = [r for r in index["modules"][mid]["releases"] if not r["prerelease"]]
    if not stable:
        raise SystemExit(f"{mid} has no stable release in the index")
    return max(stable, key=lambda r: version_key(r["version"]))


def unpack_module(index: dict, mid: str, dest: Path) -> Path:
    release = latest_stable(index, mid)
    asset = release["assets"]["module.zip"]
    data = fetch(asset["url"])
    if hashlib.sha256(data).hexdigest() != asset["sha256"]:
        raise SystemExit(f"{mid} {release['version']}: module.zip doesn't match the index")
    target = dest / f"{mid}-{release['version']}"
    zipfile.ZipFile(io.BytesIO(data)).extractall(target)
    print(f"{mid} {release['version']}", flush=True)
    return target / "src"


def _rmtree(path: Path) -> None:
    def onexc(func, p, exc):  # read-only files (Windows)
        os.chmod(p, stat.S_IWRITE)
        func(p)

    shutil.rmtree(path, onexc=onexc)


def clean(folder: Path) -> None:
    for d in DROP_DIRS:
        p = folder / d
        if p.is_dir():
            _rmtree(p)
    for d in ("cache", "logs"):
        (folder / d).mkdir()
    for f in DROP_FILES:
        (folder / f).unlink(missing_ok=True)
    for p in folder.rglob("*.old"):
        p.unlink()


def check(folder: Path, state: dict) -> None:
    launchers = ["xfc-cli.exe", "xfc-cli.cmd"] if WINDOWS else ["xfc-cli"]
    missing = [n for n in launchers if not (folder / n).is_file()]
    for mid in ("xfc.core", "xfc.manager", "entry.cli"):
        if mid not in state["modules"]:
            missing.append(mid)
    if missing:
        raise SystemExit(f"the folder lacks {', '.join(missing)}")


def check_current(index: dict, state: dict) -> None:
    """The manager reads the index without bypassing the Pages cache: right after a release it can
    install the previous version. Fail then, rather than ship it (the cache expires in minutes)."""
    old = []
    for mid, m in state["modules"].items():
        if mid in index["modules"] and index["modules"][mid].get("default"):
            latest = latest_stable(index, mid)["version"]
            if m["active"]["version"] != latest:
                old.append(f"{mid} {m['active']['version']} (latest {latest})")
    if old:
        raise SystemExit(
            f"the folder got older versions: {', '.join(old)}; the registry index was probably "
            "still cached (GitHub Pages, about 10 minutes): build again later"
        )


def modules_tsv(index: dict) -> str:
    """The modules install.sh and the Windows installer offer: id, kind, platforms, description,
    tab-separated; not the default ones (they are in the bundle), only those with a stable release.
    """
    lines = ["# id\tkind\tplatforms\tdescription (generated by build/bundle.py)"]
    for mid, m in sorted(index["modules"].items()):
        if m.get("default") or m["kind"] not in OFFERED_KINDS:
            continue
        if not any(not r["prerelease"] for r in m["releases"]):
            continue
        desc = " ".join(m["description"].split())
        lines.append(f"{mid}\t{m['kind']}\t{','.join(m['platforms'])}\t{desc}")
    return "\n".join(lines) + "\n"


def license_files(folder: Path) -> list[str]:
    """License files already in the folder (Python, modules, packages in their environments)."""
    found = []
    for p in folder.rglob("*"):
        name = p.name.upper()
        if not p.is_file() or not name.startswith(("LICENSE", "COPYING", "NOTICE")):
            continue
        rel = p.relative_to(folder).as_posix()
        if "/site-packages/pip" in rel or "/_vendor/" in rel:
            continue  # pip and the packages it vendors: covered by pip's own license file
        found.append(rel)
    return sorted(found)


def notices(folder: Path, state: dict) -> str:
    uv = state["runtime"].get("uv") or ""
    python = state["runtime"]["python"]
    uv_license = ""
    if uv:
        for name in ("LICENSE-MIT", "LICENSE-APACHE"):
            text = fetch(f"https://raw.githubusercontent.com/astral-sh/uv/{uv}/{name}").decode()
            uv_license += f"\n----- uv {uv}: {name} -----\n\n{text.strip()}\n"
    files = "\n".join(f"  {f}" for f in license_files(folder))
    stub = (
        "- The launcher programs xfc-cli.exe (and runtime/xfc-launcher*.exe) are from\n"
        "  https://github.com/XFileConverter/xfc-launcher-stub (MIT License).\n"
        if WINDOWS
        else ""
    )
    return f"""Third-party software in this folder
===================================

XFileConverter itself (the modules in modules/) is under the MIT License; each module's
LICENSE file is in its folder. This folder also contains:

- Python {python} (runtime/python-{python}/), a python-build-standalone build
  (https://github.com/astral-sh/python-build-standalone). Python is under the PSF License
  (its LICENSE.txt is listed below). The build includes libraries such as OpenSSL, SQLite,
  zlib, libffi, XZ, bzip2 and Tcl/Tk; their licenses are listed at
  https://gregoryszorc.com/docs/python-build-standalone/main/running.html#licensing
- uv {uv} (runtime/uv), by Astral, under the MIT or Apache-2.0 License (texts below).
- The Python packages in the modules' environments (for example Pillow), each with its own
  license file in its *.dist-info folder (listed below).
{stub}
License files in this folder:

{files}
{uv_license}"""


def readme(state: dict) -> str:
    cli = "xfc-cli.exe" if WINDOWS else "./xfc-cli"
    modules = "\n".join(
        f"  {mid} {m['active']['version']}" for mid, m in sorted(state["modules"].items())
    )
    return f"""XFileConverter
==============

A portable, self-updating file converter. This folder is complete: it needs no Python or
other software, and it can be moved anywhere.

  {cli} modules search image             find converters for your formats
  {cli} modules install conv.pillow      install one (here: PNG, JPEG, WebP, GIF, ...)
  {cli} convert picture.png -t webp     convert a file
  {cli} formats                          what it can read and write
  {cli} modules update                   update everything (also: modules check)
  {cli} --help

Documentation: {DOCS}
Uninstalling: delete this folder (and, if the installer added it, the xfc-cli link in
~/.local/bin or this folder's entry in your user Path).

Contents when the folder was built:
{modules}
  Python {state["runtime"]["python"]}, uv {state["runtime"].get("uv")}
"""


def pack(folder: Path, out: Path, name: str) -> Path:
    out.mkdir(parents=True, exist_ok=True)
    if WINDOWS:
        archive = out / f"{name}.zip"
        with zipfile.ZipFile(archive, "w", zipfile.ZIP_DEFLATED, compresslevel=9) as z:
            for p in sorted(folder.rglob("*")):
                arc = (Path(TOP) / p.relative_to(folder)).as_posix()
                if p.is_dir():
                    z.writestr(arc + "/", b"")
                else:
                    z.write(p, arc)
    else:
        archive = out / f"{name}.tar.gz"
        with tarfile.open(archive, "w:gz", compresslevel=9) as t:
            # symlinks stay symlinks, hard links stay hard links
            t.add(folder, arcname=TOP, filter=_owner_free)
    return archive


def _owner_free(info: tarfile.TarInfo) -> tarfile.TarInfo:
    info.uid = info.gid = 0
    info.uname = info.gname = ""
    return info


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    parser.add_argument("--out", default="dist", help="output directory (default: dist)")
    parser.add_argument("--registry", help=f"registry index URL (default: {INDEX})")
    parser.add_argument("--work", help="build directory (default: a temporary one)")
    parser.add_argument("--keep", action="store_true", help="keep the build directory")
    args = parser.parse_args()
    if shutil.which("uv") is None:
        raise SystemExit("uv must be on the PATH")

    name = f"xfileconverter-{platform_name()}"
    work = Path(args.work or tempfile.mkdtemp(prefix="xfc-bundle-")).resolve()
    work.mkdir(parents=True, exist_ok=True)
    folder = work / TOP
    if folder.exists():
        raise SystemExit(f"{folder} exists")
    try:
        url = args.registry or INDEX
        # GitHub Pages caches for minutes: a release just made must be in the bundle
        index = json.loads(fetch(f"{url}{'&' if '?' in url else '?'}t={int(time.time())}"))
        core = unpack_module(index, "xfc.core", work / "src")
        manager = unpack_module(index, "xfc.manager", work / "src")
        cmd = [sys.executable, "-I", "-c", SHIM, str(core), str(manager), "init", str(folder)]
        if args.registry:
            cmd += ["--registry", args.registry]
        subprocess.run(cmd, check=True)

        clean(folder)
        state = json.loads((folder / "state" / "installed.json").read_text(encoding="utf-8"))
        check(folder, state)
        check_current(index, state)
        (folder / "README.txt").write_text(readme(state), encoding="utf-8")
        (folder / "THIRD-PARTY-NOTICES.txt").write_text(notices(folder, state), encoding="utf-8")
        archive = pack(folder, Path(args.out).resolve(), name)
        # the contents, for the release notes
        versions = {mid: m["active"]["version"] for mid, m in sorted(state["modules"].items())}
        versions |= {f"runtime.{k}": v for k, v in state["runtime"].items() if v}
        (archive.parent / f"{name}.json").write_text(json.dumps(versions, indent=2) + "\n")
        (archive.parent / "modules.tsv").write_text(modules_tsv(index), encoding="utf-8")
        size = archive.stat().st_size / 2**20
        print(f"{archive} ({size:.1f} MiB)")
    finally:
        if not args.keep:
            _rmtree(work)
    return 0


if __name__ == "__main__":
    sys.exit(main())
