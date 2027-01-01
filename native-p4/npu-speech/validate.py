import os,json,zipfile,ctypes as c
from pathlib import Path
import numpy as np,onnx,onnxruntime as ort
from onnx import numpy_helper as nh
root=Path.cwd()
os.chdir('toolchain/p4/speech')
pack=root.parent/'output/voice-packs-plapre4-v1/plapre4-da-v1.zip'
if not Path('pack/tokenizer.model').exists():
    with zipfile.ZipFile(pack) as z:
        for name in ['model.safetensors','freja.safetensors','soren.safetensors','tokenizer.model']:z.extract(name,'pack')
path=Path('pack/model.safetensors')
with path.open('rb') as f:
    data=json.loads(f.read(int.from_bytes(f.read(8),'little')))
    start=f.tell()
model=onnx.load('../npu/span.onnx')
for v in [*model.graph.input,*model.graph.output]:v.type.tensor_type.shape.dim[0].dim_value=2
names={'proj':'0.self_attn.out_proj.weight','qkv':'1.self_attn.in_proj.weight','a':'0.norm2.weight','b':'0.norm2.bias','c1':'1.norm1.weight','d':'1.norm1.bias','up':'0.linear1.weight','down':'0.linear2.weight'}
def w(i,key):
    rel,suffix=names[key].split('.',1)
    item=data[f'flow_lm.transformer.layers.{i+int(rel)}.{suffix}']
    return np.memmap(path,dtype='<f4',mode='r',offset=start+item['data_offsets'][0],shape=tuple(item['shape'])).T
binary=model.SerializeToString()
layout=[]
blank=bytearray(binary)
for tensor in model.graph.initializer:
    if tensor.name not in names:continue
    a=nh.to_array(tensor)
    assert np.array_equal(a,w(0,tensor.name))
    loc=binary.index(tensor.raw_data)
    blank[loc:loc+a.nbytes]=bytes(a.nbytes)
    layout.append([loc,*names[tensor.name].split('.',1),tensor.name])
Path('blank').write_bytes(blank)
Path('layout.json').write_text(json.dumps(layout))
print('template ready',flush=True)
opts=ort.SessionOptions()
opts.intra_op_num_threads=2
opts.add_session_config_entry('session.intra_op.allow_spinning','0')
sessions=[]
for i in range(8):
    for loc,_,_,key in layout:
        weight=w(i,key)
        blank[loc:loc+weight.nbytes]=weight.tobytes()
    sessions.append(ort.InferenceSession(bytes(blank),opts,providers=['CPUExecutionProvider']))
P=c.POINTER(c.c_float)
cb=c.CFUNCTYPE(None,c.c_size_t,P,P,P)
calls=[0]*8
@cb
def run(i,x,y,out):
    a,b=sessions[i].run(None,{'attention':np.ctypeslib.as_array(x,(2,1024)),'residual':np.ctypeslib.as_array(y,(2,1024))})
    np.ctypeslib.as_array(out,(8192,))[:]=np.concatenate([a.ravel(),b.ravel()])
    calls[i]+=1
lib=c.CDLL(str(Path('target/release/folio_p4.dll').resolve()))
lib.compare.argtypes=[cb,c.c_size_t]
assert lib.compare(run,8)==0
x,y=[np.fromfile(f'trial{i}.pcm','f') for i in [0,8]]
n=min(len(x),len(y))
print('calls',calls,'audio',len(x)/24000,len(y)/24000,'corr',np.corrcoef(x[:n],y[:n])[0,1])
assert min(calls)>0 and np.isfinite(y).all() and np.std(y)>.001
