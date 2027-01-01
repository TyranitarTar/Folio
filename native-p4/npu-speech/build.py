"""Run from android-reader with python native-p4/npu-speech/build.py"""
from pathlib import Path
import subprocess as sp, os, zipfile, shutil
root=Path.cwd()
src=Path(__file__).resolve().parent
tools=root/'toolchain'
p=tools/'p4'
work=p/'speech'
sdk=tools/'sdk'
bt=sdk/'build-tools/35.0.0'
jar=sdk/'platforms/android-35/android.jar'
jdk=next((tools/'jdk').glob('jdk-*'))
os.environ['JAVA_HOME']=str(jdk)
os.environ['PATH']=str(jdk/'bin')+os.pathsep+os.environ['PATH']
os.chdir(work)
def run(*a):
    sp.run(list(map(str,a)),check=True)
with zipfile.ZipFile(p/'qnn.aar') as z:z.extract('classes.jar')
Path('classes').mkdir(exist_ok=True)
run('javac','-encoding','UTF-8','--release','11','-classpath',str(jar)+';classes.jar','-d','classes',src/'Trial.java',src/'P4Native.java',src/'Pack.java',src/'Batch.java',src/'Graphs.java')
run(bt/'d8.bat','--min-api','31','--lib',jar,'--output','.',*Path('classes').rglob('*.class'),'classes.jar')
run(bt/'aapt2.exe','link','-I',jar,'--manifest',src/'AndroidManifest.xml','-o','base.apk')
with zipfile.ZipFile('base.apk','a',zipfile.ZIP_DEFLATED) as apk:
    apk.write('classes.dex')
    import json
    catalog=json.loads((root/'app/src/main/assets/voice-packs.json').read_text('utf-8-sig'))
    pack=next(x for x in catalog['packs'] if x['url'].endswith('/plapre4-da-v1.zip'))
    apk.writestr('assets/pack.json',json.dumps(pack))
    for f in ('layout.json','blank'):apk.write(f,'assets/'+f)
    for f in ('CREDITS.txt','LICENSE-PTTS','LICENSE-KYUTAI'):apk.write(src.parent/f,'assets/'+f)
    apk.write('target/aarch64-linux-android/release/libfolio_p4.so','lib/arm64-v8a/libfolio_p4.so')
    for name in ('qnn','htp'):
        with zipfile.ZipFile(p/(name+'.aar')) as z:
            for file in z.namelist():
                if file.endswith('.so') and ('libonnxruntime' in file or 'libQnnHtp' in file or 'libQnnSystem' in file):
                    apk.writestr(file.replace('jni/','lib/'),z.read(file))
                elif file in ('NOTICE.txt','LICENSE.pdf'):
                    apk.writestr('assets/'+file,z.read(file))
    with zipfile.ZipFile(root.parent/'output/voice-packs-plapre4-v1/plapre4-da-v1.zip') as z:
        apk.writestr('assets/Plapre-LICENSE.txt',z.read('LICENSE.txt'))
run(bt/'zipalign.exe','-f','4','base.apk','aligned.apk')
out=root.parent/'output/Folio-NPU-Speech-v4.apk'
run(bt/'apksigner.bat','sign','--ks',tools/'android-user/debug.keystore','--ks-pass','pass:android','--out',out,'aligned.apk')
run(bt/'apksigner.bat','verify','--verbose',out)
run(bt/'aapt.exe','dump','badging',out)
