"""Verify both game packs and the upgrade signer before exporting Folio 0.20."""
from pathlib import Path
import hashlib, os, re, subprocess, zipfile, shutil, json
root = Path(__file__).resolve().parent
os.chdir(root)
os.environ["JAVA_HOME"]=str(next(p for p in Path("toolchain/jdk").iterdir() if p.is_dir()).resolve())
tools = Path("toolchain/sdk/build-tools/35.0.0")
apk = Path("app/build/outputs/apk/release/app-release.apk")
out = Path("../output/Folio-0.20.0.apk")
previous = Path("../output/Folio-0.19.1.apk")
def cert(path):
    report=subprocess.check_output([str(tools/"apksigner.bat"),"verify","--print-certs",str(path)],text=True)
    return re.search("certificate SHA-256 digest: ([0-9a-f]+)",report)[1]
assert cert(apk)==cert(previous)
info=subprocess.check_output([str(tools/"aapt.exe"),"dump","badging",str(apk)]).splitlines()[0]
assert b"versionName='0.20.0'" in info and b"versionCode='31'" in info
with zipfile.ZipFile(apk) as new, zipfile.ZipFile(previous) as old:
    assert new.testzip() is None
    key="assets/cafe-engine/"
    assert new.read(key+"miso-home.pck")==old.read(key+"miso-home.pck")
    assert new.read(key+"cafe04.pck")==Path("game/house-expansion/cat-cafe-0.4/dist/miso-home.pck").read_bytes()
    assert json.loads(new.read("assets/release-notes.json"))["releases"][0]["version"]=="0.20.0"
shutil.copyfile(apk,out)
digest=hashlib.sha256(out.read_bytes()).hexdigest()
out.with_suffix(".apk.sha256").write_text(f"{digest}  {out.name}\n",encoding="ascii")
print(info, out.stat().st_size, digest)

