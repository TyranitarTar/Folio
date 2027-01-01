from pathlib import Path
import shutil
here=Path(__file__).resolve().parent
root=here.parents[1]
dst=root/'toolchain/p4/speech'
dst.mkdir(exist_ok=True)
original=next((root/'toolchain/p4/cargo/git/checkouts').glob('xn-ptts-*/7efa269'))
vendor=dst/'vendor'
shutil.copytree(original,vendor,ignore=shutil.ignore_patterns('.git','target'),dirs_exist_ok=True)
def patch(path,a,b):
    s=path.read_text('utf8')
    assert a in s,a
    path.write_text(s.replace(a,b,1),'utf8')
t=vendor/'ptts/src/transformer.rs'
patch(t,'let (b, t, _) = query.dims3()?;\n        let d = self.attn_dim / self.num_heads;\n        let projected = self.in_proj.forward(query)?;', '''let projected = self.in_proj.forward(query)?;
        self.out_proj.forward(&self.raw_attention(&projected,rope,state,mask)?)
    }
    fn raw_attention(&self,projected:&Tensor<Q::T,Q::B>,rope:&RotaryEmbedding<Q::T,Q::B>,state:&mut StreamingMHAState<Q::T,Q::B>,mask:Option<&Tensor<Q::T,Q::B>>)->Result<Tensor<Q::T,Q::B>>{
        let (b,t,_)=projected.dims3()?;
        let d=self.attn_dim/self.num_heads;''')
patch(t,'self.out_proj.forward(&x)','Ok(x)')
with t.open('a',encoding='utf8') as f:f.write('\n'+(here/'pair.rs').read_text('utf8'))
f=vendor/'ptts/src/flow_lm.rs'
patch(f,'let t_out = self.backbone(&x, text_embeddings, s, state)?;', '''let n=crate::transformer::COUNT.load(std::sync::atomic::Ordering::Relaxed);
        let t_out=if n>0 {
            if n>=24 || self.transformer.layers.len()!=24 || b!=1 || s!=1 || text_embeddings.dim(1usize)?!=0 || state.conditions.is_some() || null_state.conditions.is_some() || self.condition_providers.is_some() {xn::bail!("Unsupported guidance inputs")}
            let both=self.transformer.paired(&x,&mut state.transformer_state,&mut null_state.transformer_state,n)?;
            let both=both.layer_norm(&self.out_norm_weight,&self.out_norm_bias,1e-5)?.reshape((2,self.dim))?;
            let a=both.narrow(0,0..1)?.contiguous()?;
            let u=both.narrow(0,1..2)?.contiguous()?;
            a.sub(&u)?.scale(Q::T::from_f32(cfg_coef))?.add(&u)?
        }else{
        let t_out = self.backbone(&x, text_embeddings, s, state)?;''')
patch(f,'let t_out = t_out.sub(&null_out)?.scale(Q::T::from_f32(cfg_coef))?.add(&null_out)?;', 't_out.sub(&null_out)?.scale(Q::T::from_f32(cfg_coef))?.add(&null_out)?};')
shutil.copytree(here.parent/'src',dst/'src',dirs_exist_ok=True)
for name in ['Cargo.lock','Cargo.toml']:shutil.copy(here.parent/name,dst/name)
patch(dst/'Cargo.toml',next(x for x in (dst/'Cargo.toml').read_text().splitlines() if x.startswith('ptts=')), 'ptts={path="vendor/ptts",default-features=false}')
(dst/'.cargo').mkdir(exist_ok=True)
(dst/'.cargo/config.toml').write_text((here.parent/'.cargo/config.toml').read_text().replace('path = "','path = "../../../native-p4/'))
shutil.copy(here/'bridge.rs',dst/'src/bridge.rs')
with (dst/'src/bridge.rs').open('a') as f:f.write('''
#[unsafe(no_mangle)]
pub extern "system" fn Java_app_folio_reader_NpuService_enable(e:JNIEnv,o:JObject,n:i32)->i32{Java_app_folio_nputrial_Trial_enable(e,o,n)}
''')
with (dst/'src/lib.rs').open('a') as f:f.write('\nmod bridge;\n')
shutil.copy(here/'desktop.rs',dst/'src/desktop.rs')
with (dst/'src/lib.rs').open('a') as f:f.write('\n#[cfg(windows)] mod desktop;\n')

