use jni::{JNIEnv,JavaVM,objects::{JObject,JFloatArray,JValue,GlobalRef}};
use std::sync::{OnceLock,Mutex,atomic::Ordering};
use ptts::transformer::{SPAN,COUNT};
static VM:OnceLock<JavaVM>=OnceLock::new();
static CALLBACK:Mutex<Option<GlobalRef>>=Mutex::new(None);
fn call(i:usize,a:&[f32],b:&[f32])->xn::Result<Vec<f32>>{
    let mut env=VM.get().unwrap().get_env().map_err(xn::Error::msg)?;
    let target=CALLBACK.lock().unwrap().as_ref().unwrap().clone();
    let result=env.with_local_frame(12,|env|->jni::errors::Result<Vec<f32>>{
        thread_local!{static ARRAYS:std::cell::OnceCell<[GlobalRef;3]>=const{std::cell::OnceCell::new()};}
        let [a1,a2,a3]=ARRAYS.with(|cell|->jni::errors::Result<_>{
            if let Some(v)=cell.get(){return Ok(v.clone())}
            let mut array=|n|{let v=env.new_float_array(n)?;env.new_global_ref(v)};
            let v=[array(2048)?,array(2048)?,array(8192)?];
            let _=cell.set(v.clone());Ok(v)
        })?;
        let x:&JFloatArray=a1.as_obj().into();
        let y:&JFloatArray=a2.as_obj().into();
        let z:&JFloatArray=a3.as_obj().into();
        env.set_float_array_region(x,0,a)?;
        env.set_float_array_region(y,0,b)?;
        let ok=env.call_method(target.as_obj(),"span","(I[F[F[F)Z",&[JValue::Int(i as i32),JValue::Object(x),JValue::Object(y),JValue::Object(z)])?.z()?;
        if !ok{return Ok(vec![])}
        let mut v=vec![0f32;8192];
        env.get_float_array_region(z,0,&mut v)?;
        Ok(v)
    });
    if env.exception_check().unwrap_or(false){let _=env.exception_clear();}
    result.map_err(xn::Error::msg)
}
#[unsafe(no_mangle)]
pub extern "system" fn Java_app_folio_nputrial_Trial_enable(env:JNIEnv,obj:JObject,n:i32)->i32{
    if !(0..24).contains(&n){return -1}
    COUNT.store(0,Ordering::Relaxed);
    let mut g=CALLBACK.lock().unwrap();
    *g=None;
    if n>0{
        let Ok(vm)=env.get_java_vm() else{return -1};
        let _=VM.set(vm);
        let Ok(r)=env.new_global_ref(obj) else{return -1};
        *g=Some(r);
        let _=SPAN.set(call);
        COUNT.store(n as usize,Ordering::Relaxed);
    }
    n
}
