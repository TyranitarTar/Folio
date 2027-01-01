use super::*;
use jni::{JNIEnv,objects::{JObject,JString},sys::{jboolean,jlong,jint,jfloatArray}};
use std::sync::{Arc,Mutex,LazyLock};
use std::collections::HashMap;
use std::sync::atomic::AtomicI64;
struct Slot{engine:Engine, stop:[AtomicBool;4]}
static NEXT:AtomicI64=AtomicI64::new(1);
static MAP:LazyLock<Mutex<HashMap<i64,Arc<Slot>>>>=LazyLock::new(Default::default);
fn get(id:i64)->Result<Arc<Slot>>{
 MAP.lock().unwrap().get(&id).cloned().ok_or_else(||anyhow::anyhow!("Voice closed"))
}
fn guarded<T:Default>(mut env:JNIEnv,f:impl FnOnce(&mut JNIEnv)->Result<T>)->T{
 match std::panic::catch_unwind(std::panic::AssertUnwindSafe(||f(&mut env))).unwrap_or_else(|_|Err(anyhow::anyhow!("Native speech error"))){
 Ok(x)=>x,Err(e)=>{let _=env.throw_new("java/lang/IllegalStateException",format!("Plapre 4: {e:#}")); T::default()}
 }
}
#[unsafe(no_mangle)]
pub extern "system" fn Java_app_folio_reader_P4Native_open(env:JNIEnv,_:JObject,folder:JString,nano:jboolean,n:jint)->jlong{
 guarded(env,|e|{
 let dir:String=e.get_string(&folder)?.into();
 let engine=if n==0 && nano==0 {Engine::vulkan(&dir)?.0} else {Engine::new(&dir,nano!=0,n as usize)?};
 let id=NEXT.fetch_add(1,Ordering::Relaxed);
 MAP.lock().unwrap().insert(id,Arc::new(Slot{engine,stop:std::array::from_fn(|_|false.into())}));Ok(id)
 })
}
#[unsafe(no_mangle)]
pub extern "system" fn Java_app_folio_reader_P4Native_generate(env:JNIEnv,_:JObject,id:jlong,v:jint,text:JString,lane:jint,width:jint)->jfloatArray{
 guarded(env,|e|{
 let s=get(id)?;
 let text:String=e.get_string(&text)?.into();
 let lane=lane as usize;
 ensure!(lane<4);
 crate::model::LANE.set(lane);
 xn::threadpool::set_lane(lane);
 let pcm=s.engine.render_width(v as usize,&text,&s.stop[lane],width as usize)?;
 let a=e.new_float_array(pcm.len() as i32)?;
 e.set_float_array_region(&a,0,&pcm)?;Ok(a.into_raw())
 })
}
#[unsafe(no_mangle)]
pub extern "system" fn Java_app_folio_reader_P4Native_stop(_:JNIEnv,_:JObject,id:jlong,value:jboolean,lane:jint){
 if let Ok(s)=get(id){if let Some(flag)=s.stop.get(lane as usize){flag.store(value!=0,Ordering::Relaxed)}}
}
#[unsafe(no_mangle)]
pub extern "system" fn Java_app_folio_reader_P4Native_close(_:JNIEnv,_:JObject,id:jlong){
 MAP.lock().unwrap().remove(&id);
}
