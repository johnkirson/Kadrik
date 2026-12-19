"""Download the latest successful Kadrik main build. Never sign or execute it."""
import hashlib
import json
import plistlib
import subprocess
import tempfile
import zipfile
from pathlib import Path

REPO = "johnkirson/Kadrik"
OUT = Path(__file__).resolve().parents[1] / "output" / "updates"


def gh(*args):
    return subprocess.run(
        ["gh", "run", *args, "--repo", REPO], check=True, stdout=subprocess.PIPE,
        stdin=subprocess.DEVNULL, timeout=120
    ).stdout


def digest(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def fetch():
    runs = json.loads(gh("list", "--workflow", "kadrik.yml", "--branch", "main",
                         "--event", "push", "--status", "success", "--limit", "1",
                         "--json", "databaseId,headSha,number"))
    if not runs:
        raise RuntimeError("No successful main build")
    build = runs[0]
    OUT.mkdir(parents=True, exist_ok=True)
    target = OUT / "Kadrik.ipa"
    state = OUT / "build.json"
    if state.exists() and target.exists():
        previous = json.loads(state.read_bytes())
        if previous["number"] > build["number"]:
            raise RuntimeError("Refusing to downgrade")
        if previous["databaseId"] == build["databaseId"] and digest(target) == previous["sha256"]:
            print("Already downloaded", previous["version"])
            return
    with tempfile.TemporaryDirectory(dir=OUT) as folder:
        gh("download", str(build["databaseId"]), "--name", "Kadrik-iPad", "--dir", folder)
        ipa = Path(folder) / "Kadrik.ipa"
        sha = digest(ipa)
        if sha != (Path(folder) / "Kadrik.ipa.sha256").read_text().split()[0]:
            raise ValueError("Checksum mismatch")
        with zipfile.ZipFile(ipa) as z:
            info = plistlib.loads(z.read("Payload/Kadrik.app/Info.plist"))
            if (info["CFBundleIdentifier"] != "studio.kadrik.ipad" or
                    int(info["CFBundleVersion"]) != build["number"] or
                    info["UIDeviceFamily"] != [2] or z.testzip() is not None or
                    not z.getinfo("Payload/Kadrik.app/Kadrik").file_size):
                raise ValueError("Unexpected IPA")
        build.update(sha256=sha, version=info["CFBundleShortVersionString"])
        meta = Path(folder) / "build.json"
        meta.write_text(json.dumps(build, indent=2))
        ipa.replace(target)
        meta.replace(state)
        print(target, build)


if __name__ == "__main__":
    fetch()
