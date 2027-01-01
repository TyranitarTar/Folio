"""Export the real contiguous transformer span between two attention kernels."""
import json, zipfile
from pathlib import Path
import numpy as np
import onnx
from onnx import helper as h, numpy_helper as nh, TensorProto as T
import onnxruntime as ort

out=Path('toolchain/p4/npu')
base=onnx.load(out/'ffn-1.onnx')
with zipfile.ZipFile('../output/voice-packs-plapre4-v1/plapre4-da-v1.zip') as archive:
    with archive.open('model.safetensors') as f:
        meta=json.loads(f.read(int.from_bytes(f.read(8),'little')))
        start=f.tell()
        weights={}
        names={'proj':'0.self_attn.out_proj.weight','qkv':'1.self_attn.in_proj.weight',
               'a':'0.norm2.weight','b':'0.norm2.bias','c1':'1.norm1.weight','d':'1.norm1.bias'}
        for key in sorted(names,key=lambda k:meta['flow_lm.transformer.layers.'+names[k]]['data_offsets'][0]):
            spec=meta['flow_lm.transformer.layers.'+names[key]]
            assert spec['dtype']=='F32'
            lo,hi=spec['data_offsets']
            f.seek(start+lo)
            weights[key]=np.frombuffer(f.read(hi-lo),dtype='<f4').reshape(spec['shape']).T.copy()

def node(op,names,y,**attrs):
    return h.make_node(op,names.split(),[y],**attrs)

def norm(x,a,b,y):
    return node('LayerNormalization',f'{x} {a} {b}',y,axis=-1,epsilon=1e-5)

def reference(x,a,b):
    v=x-x.mean(-1,keepdims=True)
    return v/np.sqrt((v*v).mean(-1,keepdims=True)+1e-5)*weights[a]+weights[b]

def val(k,width):
    return h.make_tensor_value_info(k,T.FLOAT,[1,width])

chain=h.make_graph([
    node('MatMul','attention proj','projected'),node('Add','residual projected','skip'),
    norm('skip','a','b','normalized'),*base.graph.node,
    node('Add','skip out','state'),norm('state','c1','d','next_norm'),
    node('MatMul','next_norm qkv','packed')
], 'P4_0_to_1',[val('attention',1024),val('residual',1024)],
   [val('state',1024),val('packed',3072)],
   [*base.graph.initializer,*[nh.from_array(w,k) for k,w in weights.items()]])
span=h.make_model(chain,opset_imports=[h.make_opsetid('',17)],ir_version=9)
opts=ort.SessionOptions()
opts.intra_op_num_threads=4
opts.graph_optimization_level=ort.GraphOptimizationLevel.ORT_DISABLE_ALL
up,down=[nh.to_array(w) for w in base.graph.initializer[:2]]
def ff(x):
    z=x@up
    return (z/(1+np.exp(np.clip(-1.5957691216*(z+.044715*z**3),-80,80))))@down

offsets=[]
for name,model in [('layer',base),('span',span)]:
    path=out/(name+'.onnx')
    original=model.SerializeToString()
    path.write_bytes(original)
    changes=None
    for m in (1,2,4,8,16,32):
        for v in [*model.graph.input,*model.graph.output]:
            v.type.tensor_type.shape.dim[0].dim_value=m
        onnx.checker.check_model(model)
        binary=model.SerializeToString()
        if m==2:
            changes=[i for i in range(len(original)-1024,len(original)) if original[i]!=binary[i]]
            assert len(changes)==len(model.graph.input)+len(model.graph.output)
            offsets.append('{'+','.join(map(str,changes))+'}')
        buf=bytearray(original)
        for i in changes or []:buf[i]=m
        assert buf==binary
        sess=ort.InferenceSession(binary,opts,providers=['CPUExecutionProvider'])
        rng=np.random.default_rng(42)
        x,r=rng.standard_normal((2,m,1024)).astype('f')
        if name=='layer':
            expected=[ff(x)]
            inputs={'normalized':x}
        else:
            skip=r+x@weights['proj']
            state=skip+ff(reference(skip,'a','b'))
            expected=[state,reference(state,'c1','d')@weights['qkv']]
            inputs={'attention':x,'residual':r}
        actual=sess.run(None,inputs)
        errors=[np.linalg.norm(a-b)/np.linalg.norm(b) for a,b in zip(actual,expected)]
        print(name,m,errors,flush=True)
        assert max(errors)<1e-4
        del sess
(out/'Shapes.java').write_text('package app.folio.nputrial; class Shapes {static final int[][] OFFSETS={'+','.join(offsets)+'};}')
