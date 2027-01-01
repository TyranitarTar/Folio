#![allow(dead_code)]
mod config; mod model; mod rng; mod weights; mod text; mod tokenizer;
mod defaults { pub const DEFAULT_EOS_THRESHOLD:f32=-4.;pub const DEFAULT_SAMPLER_DECODE_STEPS:usize=1; }
mod download {
 pub fn download_if_necessary(s:&str)->anyhow::Result<std::path::PathBuf>{
 let p=std::path::PathBuf::from(s);anyhow::ensure!(p.is_file(),"Missing local weights");Ok(p)
 }
}
use std::{path::Path,sync::atomic::{AtomicBool,Ordering}};
use anyhow::{Result,ensure};
use model::{TtsModel,VoiceState,SpeechBackend};
struct Speech<Q:SpeechBackend>{net:TtsModel<Q>, voices:[VoiceState<Q>;2]}
trait Generate: Send + Sync {
 fn generate(&self,voice:usize,text:&str,stop:&AtomicBool,cb:&mut(dyn FnMut(&[f32])->Result<()>+Send))->Result<()>;
}
impl<Q:SpeechBackend> Generate for Speech<Q>{
 fn generate(&self,v:usize,text:&str,stop:&AtomicBool,cb:&mut(dyn FnMut(&[f32])->Result<()>+Send))->Result<()>{
 self.net.generate_audio_stream(&self.voices[v],text,80,None,stop,cb)
 }
}
fn load<Q:SpeechBackend>(p:&Path,nano:bool,dev:Q::B)->Result<Box<dyn Generate>>{
 let mut config=config::Config::parse(if nano {include_str!("plapre-4-nano.yaml")}else{include_str!("plapre-4.yaml")})?;
 config.weights_path=Some(p.join("model.safetensors").to_string_lossy().into());
 config.flow_lm.lookup_table.tokenizer_path=p.join("tokenizer.model").to_string_lossy().into();
 let net=TtsModel::<Q>::load(config,config::Origin::Custom("Folio".into()),&Default::default(),dev)?;
 let voices=[net.import_state(&p.join("freja.safetensors"))?,net.import_state(&p.join("soren.safetensors"))?];
 Ok(Box::new(Speech{net,voices}))
}
pub struct Engine { threads:usize,speech: Box<dyn Generate>, fir:[f32;257] }
impl Engine {
 pub fn vulkan(folder:&str)->Result<(Self,String)>{
 use xn::{Backend,Tensor,vulkan_backend::Device};
 let dev=Device::new(0)?;
 let a=Tensor::from_vec(vec![1f32,2.,3.,4.],(2,2),&dev)?;
 let b=a.matmul(&a)?.to_vec()?;
 ensure!(b==vec![7.,10.,15.,22.],"Vulkan validation failed");
 let name=dev.name();
 let speech=load::<xn::Unquantized<f32,Device>>(Path::new(folder),false,dev)?;
 Ok((Self{threads:1,speech,fir:include!("plapre-4.fir")},name))
 }
 pub fn new(folder:&str,nano:bool,threads:usize)->Result<Self>{
 ensure!((1..=8).contains(&threads));
 xn::set_num_threads(threads);
 let p=Path::new(folder);
 let speech=if nano {load::<xn::quantized::Q80F32>(p,true,xn::CPU)?}else{load::<xn::Unquantized<f32,xn::CpuDevice>>(p,false,xn::CPU)?};
 Ok(Self{threads,speech,fir:if nano{include!("plapre-4-nano.fir")}else{include!("plapre-4.fir")}})
 }
 pub fn render(&self,v:usize,text:&str,stop:&AtomicBool)->Result<Vec<f32>>{
 ensure!(v<2 && !text.trim().is_empty() && text.len()<6000);
 self.render_width(v,text,stop,self.threads)
 }
 pub fn render_width(&self,v:usize,text:&str,stop:&AtomicBool,width:usize)->Result<Vec<f32>>{
 ensure!((1..=8).contains(&width) && v<2 && !text.trim().is_empty() && text.len()<6000);
 xn::set_num_threads(width); let mut samples=vec![0f32;128];
 self.speech.generate(v,text,stop,&mut |part|{
 ensure!(!stop.load(Ordering::Relaxed) && samples.len()+part.len()<24000*120);
 samples.extend_from_slice(part); Ok(())
 })?;
 ensure!(samples.len()>128 && !stop.load(Ordering::Relaxed));
 samples.extend([0.;128]);
 let mut out=Vec::with_capacity(samples.len()-256);
 for chunk in samples.windows(257) {
 let mut sums=[0f32;8];
 for i in (0..256).step_by(8){ for k in 0..8 {sums[k]+=chunk[i+k]*self.fir[i+k];} }
 let y=sums.iter().sum::<f32>()+chunk[256]*self.fir[256];ensure!(y.is_finite());out.push(y);
 }
 let gain=0.97/out.iter().fold(0.97f32,|a,b|a.max(b.abs()));
 for y in &mut out{*y*=gain;}
 Ok(out)
 }
}
#[cfg(target_os="android")] mod android;

