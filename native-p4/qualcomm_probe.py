"""Export one real Plapre 4 feed-forward block for later QNN profiling.
Usage: python qualcomm_probe.py model.safetensors scratch_directory
Requires numpy, onnx and onnxruntime. No weights or user input are uploaded.
"""
import json, sys
from pathlib import Path
import numpy as np
import onnx
from onnx import helper as h, numpy_helper as nh, TensorProto as T
import onnxruntime as ort

path, out = map(Path, sys.argv[1:])
out.mkdir(exist_ok=True, parents=True)
with path.open('rb') as f:
    meta=json.loads(f.read(int.from_bytes(f.read(8),'little')))
    offset=f.tell()

def weight(n):
    spec=meta[f'flow_lm.transformer.layers.0.linear{n}.weight']
    assert spec['dtype']=='F32'
    return np.memmap(path,dtype='<f4',mode='r',offset=offset+spec['data_offsets'][0],shape=tuple(spec['shape']))

a,b=weight(1),weight(2)
constants=[nh.from_array(w,k) for k,w in [('up',a.T.copy()),('down',b.T.copy()),('coef',np.array(.044715,'f')),('scale',np.array(1.5957691216,'f'))]]
nodes=[h.make_node(op,inputs.split(),[output]) for op,inputs,output in [
    ('MatMul','normalized up','x'),('Mul','x x','x2'),('Mul','x x2','x3'),
    ('Mul','x3 coef','c'),('Add','x c','u'),('Mul','scale u','v'),
    ('Sigmoid','v','s'),('Mul','x s','g'),('MatMul','g down','out')]]
for m in (1,2,4):
    def val(name):return h.make_tensor_value_info(name,T.FLOAT,[m,1024])
    graph=h.make_graph(nodes,'Plapre4_FFN0',[val('normalized')],[val('out')],constants)
    model=h.make_model(graph,opset_imports=[h.make_opsetid('',17)],ir_version=9)
    onnx.checker.check_model(model)
    p=out/f'ffn-{m}.onnx'
    onnx.save(model,p)
    x=np.random.default_rng(42).standard_normal((m,1024)).astype('f')
    z=x@a.T
    expected=(z/(1+np.exp(-1.5957691216*(z+.044715*z**3))))@b.T
    session=ort.InferenceSession(str(p),providers=['CPUExecutionProvider'])
    actual=session.run(None,{'normalized':x})[0]
    np.testing.assert_allclose(actual,expected,rtol=1e-4,atol=2e-5)
    print(m,'rows, max abs error',abs(actual-expected).max(),session.get_providers())
