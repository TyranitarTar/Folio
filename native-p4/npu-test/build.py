"""Run from android-reader with python native-p4/npu-test/build.py"""
from pathlib import Path
import subprocess as sp, os, zipfile, shutil
root=Path.cwd()
src=Path(__file__).resolve().parent
tools=root/'toolchain'
p=tools/'p4'
work=p/'npu'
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
run('javac','-encoding','UTF-8','--release','11','-classpath',str(jar)+';classes.jar','-d','classes',src/'Trial.java','Shapes.java')
run(bt/'d8.bat','--min-api','31','--lib',jar,'--output','.',*Path('classes').rglob('*.class'),'classes.jar')
run(bt/'aapt2.exe','link','-I',jar,'--manifest',src/'AndroidManifest.xml','-o','base.apk')
with zipfile.ZipFile('base.apk','a',zipfile.ZIP_DEFLATED) as apk:
    apk.write('classes.dex')
    for graph in ('layer','span'): apk.write(graph+'.onnx','assets/'+graph+'.onnx')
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
out=root.parent/'output/Folio-NPU-Test-v2.apk'
run(bt/'apksigner.bat','sign','--ks',tools/'android-user/debug.keystore','--ks-pass','pass:android','--out',out,'aligned.apk')
run(bt/'apksigner.bat','verify','--verbose',out)
run(bt/'aapt.exe','dump','badging',out)
