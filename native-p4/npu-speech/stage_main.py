from pathlib import Path
import zipfile,shutil,re
root=Path('app/src/main')
libs=root/'jniLibs/arm64-v8a'
assets=root/'assets/npu'
assets.mkdir(exist_ok=True)
p=Path('toolchain/p4')
Path('app/libs').mkdir(exist_ok=True)
for name in ['qnn','htp']:
 with zipfile.ZipFile(p/(name+'.aar')) as z:
    for file in z.namelist():
        n=Path(file).name
        if n=='classes.jar' and name=='qnn':Path('app/libs/ort-qnn.jar').write_bytes(z.read(file))
        if n in ('LICENSE.pdf','NOTICE.txt'):(assets/n).write_bytes(z.read(file))
        if n in ('libonnxruntime.so','libonnxruntime4j_jni.so','libQnnHtp.so','libQnnHtpPrepare.so','libQnnSystem.so','libQnnHtpV81Skel.so','libQnnHtpV81Stub.so'):
            b=z.read(file)
            if name=='qnn':
                assert b.count(b'libonnxruntime.so\0')==1
                b=b.replace(b'libonnxruntime.so\0',b'libfolionpuort.so\0')
            (libs/n.replace('libonnxruntime.so','libfolionpuort.so')).write_bytes(b)
shutil.copy(p/'speech/target/aarch64-linux-android/release/libfolio_p4.so',libs)
shutil.copy(p/'speech/layout.json',assets)
# Store the graph skeleton without the empty weight arrays.
import gzip
(assets/'blank.bin').write_bytes(gzip.compress((p/'speech/blank').read_bytes(),mtime=0))
