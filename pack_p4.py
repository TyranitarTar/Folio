from pathlib import Path
import hashlib,json,wave,array,zipfile
dest=Path('../output/voice-packs-plapre4-v1')
dest.mkdir(exist_ok=True)
base='https://github.com/TyranitarTar/Folio/releases/download/voice-packs-plapre4-v1/'
catalog=Path('app/src/main/assets/voice-packs.json')
j=json.loads(catalog.read_text('utf8'))
packs=[]
def spec(p):
 h=hashlib.sha256()
 with p.open('rb') as f:
  for b in iter(lambda:f.read(1048576),b''):h.update(b)
 return dict(bytes=p.stat().st_size,sha256=h.hexdigest())
for nano in [True,False]:
 model='plapre-4'+('-nano' if nano else '')
 src=Path('toolchain/p4')/model
 tag='plapre4'+('nano' if nano else '')
 label='Plapre 4'+(' Nano' if nano else '')
 meta=json.loads(src.with_suffix('.meta').read_text('utf-8-sig'))
 version=tag+'-'+meta['sha'][:10]+'-xn-v1'
 license='AI speech · syv.ai '+label+' (based on Kyutai Pocket TTS) · CC BY 4.0 · https://huggingface.co/syvai/'+model+' · https://creativecommons.org/licenses/by/4.0/ · Original model files, Folio native runtime.'
 archive=dest/(tag+'-da-v1.zip')
 files=[]
 (src/'LICENSE.txt').write_text(license+'\nRevision '+meta['sha']+'\n','utf8')
 with zipfile.ZipFile(archive,'w',zipfile.ZIP_STORED) as z:
  for n in ('model.safetensors','tokenizer.model','freja.safetensors','soren.safetensors','LICENSE.txt'):
   p=src/n
   row=spec(p)
   if n!='LICENSE.txt':
    original=next(a for a in meta['siblings'] if a['rfilename'].split('/')[-1]==n)
    assert original['size']==row['bytes']
    if 'lfs' in original:assert original['lfs']['sha256']==row['sha256']
   files.append(dict(name=n,**row))
   z.write(p,n)
 voices=[]
 for i,s in enumerate(['Freja','Soren']):
  data=array.array('f',(src/(s+'.raw')).read_bytes())
  assert max(data)>.02 and min(data)<-.02
  sample=dest/(tag+'-'+s+'.wav')
  with wave.open(str(sample),'wb') as w:
   w.setparams((1,2,24000,0,'NONE',''))
   w.writeframes(array.array('h',(round(x*32767) for x in data)).tobytes())
  voices.append(dict(id=str(i),label=['Freja','Søren'][i],language='da',sample=dict(url=base+sample.name,**spec(sample))))
 pack=dict(id=tag,backend=tag,label=label+' · Dansk',runtime='pocket-xn-v1',languages=['da'],url=base+archive.name,version=version,files=files,expandedBytes=sum(a['bytes'] for a in files),voices=voices,license=license,**spec(archive))
 print(tag,pack['bytes'])
 packs.append(pack)
j['packs']=[p for p in j['packs'] if not p['id'].startswith('plapre4')]+packs
catalog.write_text(json.dumps(j,ensure_ascii=False,indent=2)+'\n','utf8')

