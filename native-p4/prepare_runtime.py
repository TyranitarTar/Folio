"""Adapt xn's process-global CPU pool for serial, repeatable phone benchmarks."""
from pathlib import Path
import os,shutil
root=Path(__file__).resolve().parent
cache=Path(os.environ['CARGO_HOME'])/'registry/src'
src=next(cache.glob('*/xn-0.2.11'))
dest=root/'xn-local'
if not dest.exists():shutil.copytree(src,dest)
def patch(file,*pairs):
 s=(src/file).read_text('utf8')
 for a,b in pairs:
  assert a in s,a
  s=s.replace(a,b)
 (dest/file).write_text(s,'utf8')
# Change width only between complete requests on Folio's serial native worker.
patch('src/threadpool.rs',('static POOL: OnceLock<Pool> = OnceLock::new();','''static POOLS: [OnceLock<Pool>; 8] = [const { OnceLock::new() };8];
fn selected_pool() -> &'static OnceLock<Pool> {
    &POOLS[crate::get_num_threads().clamp(1,8)-1]
}'''),('POOL.get','selected_pool().get'))
patch('src/utils.rs',('''    #[cfg(not(all(target_arch = "wasm32", target_os = "unknown")))]
    unsafe {
        std::env::set_var("RAYON_NUM_THREADS", num_threads.to_string());
    }''',''))
(root/'.cargo').mkdir(exist_ok=True)
(root/'.cargo/config.toml').write_text('[patch.crates-io]\nxn = { path = "xn-local" }\n')

# Some virtual x86 CPUs expose F16C without OS support for AVX registers.
src=next(cache.glob('*/half-2.7.1'))
dest=root/'half-local'
if not dest.exists():shutil.copytree(src,dest)
patch('src/binary16/arch.rs',('if is_x86_feature_detected!("f16c") {','if is_x86_feature_detected!("avx") && is_x86_feature_detected!("f16c") {'))
with (root/'.cargo/config.toml').open('a') as f:f.write('half = { path = "half-local" }\n')
