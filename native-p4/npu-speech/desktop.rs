use std::sync::OnceLock;
type Callback=extern "C" fn(usize,*const f32,*const f32,*mut f32);
static CB:OnceLock<Callback>=OnceLock::new();
#[unsafe(no_mangle)]
pub extern "C" fn compare(cb:Callback,n:usize)->i32{
 let _=CB.set(cb);
 let _=ptts::transformer::SPAN.set(|i,x,y|{
 let mut out=vec![0f32;8192];CB.get().unwrap()(i,x.as_ptr(),y.as_ptr(),out.as_mut_ptr());Ok(out)});
 let run=||->anyhow::Result<()>{
 let model=crate::Engine::new("pack",false,4)?;
 for k in [0,n]{
 ptts::transformer::COUNT.store(k,std::sync::atomic::Ordering::Relaxed);
 let pcm=model.render(0,"Hun åbner forsigtigt sin bog og finder sin gamle plads.",&false.into())?;
 std::fs::write(format!("trial{k}.pcm"),pcm.iter().flat_map(|x|x.to_le_bytes()).collect::<Vec<_>>())?;
 }
 Ok(())};
 match run(){Ok(())=>0,Err(e)=>{eprintln!("{e:?}");1}}
}
