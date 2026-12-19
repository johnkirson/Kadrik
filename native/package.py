"""Run 'python native/package.py' to package only the app and bundled scenes."""
from pathlib import Path
from zipfile import ZipFile, ZIP_DEFLATED
from hashlib import sha256

root = Path(__file__).resolve().parent
app = root / "Kadrik.swiftpm"
archive = root / "Kadrik-Swift-1.2.zip"
files = sorted(app.glob("*.swift")) + [app / "Examples" / f"{i}.jpg" for i in range(12)]
files += [app / "Examples" / f"rig{i}.png" for i in range(2)]
assert app / "Package.swift" in files
assert all(path.is_file() and not path.is_symlink() for path in files)
with ZipFile(archive, "w", compression=ZIP_DEFLATED) as z:
    for path in files:
        z.write(path, path.relative_to(root).as_posix())
with ZipFile(archive) as z:
    assert z.testzip() is None
    assert len(z.namelist()) == len(files)
    for path in files:
        assert z.read(path.relative_to(root).as_posix()) == path.read_bytes()
print(len(files), archive.stat().st_size, sha256(archive.read_bytes()).hexdigest())
