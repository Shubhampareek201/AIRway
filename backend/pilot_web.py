"""Package a release web build and serve it on the existing pilot origin.

The free Python service has no Flutter SDK. Store the pinned browser runtime
separately so changing the UI does not duplicate it in Git history.
"""
import gzip
import sys
from pathlib import Path, PurePosixPath
from tempfile import TemporaryDirectory
from zipfile import ZIP_DEFLATED, ZipFile, ZipInfo

ROOT = Path(__file__).resolve().parent
RUNTIME = {"canvaskit/canvaskit.js", "canvaskit/canvaskit.wasm"}
CLIENT = {"index.html", "flutter_bootstrap.js", "main.dart.js", "icon.png", "manifest.json"}
BUNDLES = {"pilot-client.zip": CLIENT, "pilot-runtime.zip": RUNTIME}


def allowed(name, required):
    path = PurePosixPath(name)
    if path.is_absolute() or "\\" in name or any(p.startswith(".") for p in path.parts):
        return False
    return name in required or (
        required == CLIENT and name.startswith("assets/") and not name.endswith(".map")
    )


def pack(build):
    if '<base href="/iphone/">' not in (build / "index.html").read_text():
        raise ValueError("Build the client with --base-href /iphone/")
    for bundle, required in BUNDLES.items():
        names = set(required)
        if required == CLIENT:
            names.update(p.relative_to(build).as_posix() for p in (build / "assets").rglob("*")
                         if p.is_file() and allowed(p.relative_to(build).as_posix(), required))
        with ZipFile(ROOT / bundle, "w") as archive:
            for name in sorted(names):
                archive.writestr(ZipInfo(name), (build / name).read_bytes(),
                                 compress_type=ZIP_DEFLATED, compresslevel=9)


def install(destination):
    destination.mkdir(exist_ok=True)
    with TemporaryDirectory(dir=destination) as scratch:
        stage = Path(scratch)
        for bundle, required in BUNDLES.items():
            with ZipFile(ROOT / bundle) as archive:
                if not required.issubset(archive.namelist()):
                    raise ValueError("Incomplete pilot build")
                for member in archive.infolist():
                    if not allowed(member.filename, required):
                        raise ValueError("Unexpected file in pilot build")
                    path = stage / member.filename
                    path.parent.mkdir(exist_ok=True, parents=True)
                    data = archive.read(member)
                    path.write_bytes(data)
                    if len(data) > 1024 and path.suffix in {".wasm", ".js", ".json", ".ttf", ".otf"}:
                        path.with_name(path.name + ".gz").write_bytes(gzip.compress(data, 4, mtime=0))
        current = destination / "iphone"
        if current.exists():
            import shutil
            shutil.rmtree(current)
        stage.rename(current)


if __name__ == "__main__":
    if sys.argv[1:] == ["install"]:
        install(ROOT / "pilot-public")
    elif len(sys.argv) == 3 and sys.argv[1] == "pack":
        pack(Path(sys.argv[2]))
    else:
        sys.exit("Use pilot_web.py pack ../app/build/web or pilot_web.py install")
