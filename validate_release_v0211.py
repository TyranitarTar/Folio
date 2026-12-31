"""Verify the Danish packs, native libraries and upgrade signer for Folio 0.21."""
from pathlib import Path
import hashlib, os, re, subprocess, zipfile, shutil, json
root = Path(__file__).resolve().parent
os.chdir(root)
os.environ["JAVA_HOME"]=str(next(p for p in Path("toolchain/jdk").iterdir() if p.is_dir()).resolve())
tools = Path("toolchain/sdk/build-tools/35.0.0")
apk = Path("app/build/outputs/apk/release/app-release.apk")
out = Path("../output/Folio-0.21.1.apk")
previous = Path("../output/Folio-0.21.0.apk")
def cert(path):
    report=subprocess.check_output([str(tools/"apksigner.bat"),"verify","--print-certs",str(path)],text=True)
    return re.search("certificate SHA-256 digest: ([0-9a-f]+)",report)[1]
assert cert(apk)==cert(previous)
info=subprocess.check_output([str(tools/"aapt.exe"),"dump","badging",str(apk)]).splitlines()[0]
assert b"versionName='0.21.1'" in info and b"versionCode='33'" in info
with zipfile.ZipFile(apk) as new, zipfile.ZipFile(previous) as old:
    assert new.testzip() is None
    key="assets/cafe-engine/"
    assert new.read(key+"miso-home.pck")==old.read(key+"miso-home.pck")
    assert new.read(key+"cafe04.pck")==Path("game/house-expansion/cat-cafe-0.4/dist/miso-home.pck").read_bytes()
    assert json.loads(new.read("assets/release-notes.json"))["releases"][0]["version"]=="0.21.1"
    for asset in ('voice-packs.json','AI_VOICE_LICENSES.txt','release-notes.json'):
        assert new.read('assets/'+asset)==Path('app/src/main/assets',asset).read_bytes(),asset
    assert not any(n.endswith('.safetensors') for n in new.namelist())
    for abi in ('arm64-v8a','x86_64'):
        blob=new.read('lib/'+abi+'/libfolio_p4.so')
        for method in ('open','close','generate','stop'):
            assert ('Java_app_folio_reader_P4Native_'+method).encode() in blob
    for p in json.loads(new.read('assets/voice-packs.json'))['packs']:
        if not p['id'].startswith('plapre4'):continue
        for a in [p]+[v['sample'] for v in p['voices']]:
            f=Path('../output/voice-packs-plapre4-v1',a['url'].split('/')[-1])
            assert f.stat().st_size==a['bytes']
            h=hashlib.sha256()
            with f.open('rb') as handle:
                for chunk in iter(lambda:handle.read(1048576),b''):h.update(chunk)
            assert h.hexdigest()==a['sha256']
shutil.copyfile(apk,out)
digest=hashlib.sha256(out.read_bytes()).hexdigest()
out.with_suffix(".apk.sha256").write_text(f"{digest}  {out.name}\n",encoding="ascii")
print(info, out.stat().st_size, digest)

