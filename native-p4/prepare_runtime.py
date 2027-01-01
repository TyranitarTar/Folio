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
# Use independent pools per lane. Decoder threads inherit lane and width explicitly.
patch('src/threadpool.rs',('static POOL: OnceLock<Pool> = OnceLock::new();','''static POOLS: [OnceLock<Pool>; 32] = [const { OnceLock::new() };32];
thread_local! { static LANE: std::cell::Cell<usize> = const { std::cell::Cell::new(0) }; }
pub fn set_lane(n:usize){LANE.set(n.min(3));}
fn selected_pool() -> &'static OnceLock<Pool> {
    &POOLS[LANE.get()*8+crate::get_num_threads().clamp(1,8)-1]
}'''),('POOL.get','selected_pool().get'))
patch('src/utils.rs',('''    #[cfg(not(all(target_arch = "wasm32", target_os = "unknown")))]
    unsafe {
        std::env::set_var("RAYON_NUM_THREADS", num_threads.to_string());
    }''',''),('static NUM_THREADS: std::sync::atomic::AtomicUsize = std::sync::atomic::AtomicUsize::new(0);','thread_local! { static NUM_THREADS: std::cell::Cell<usize> = const { std::cell::Cell::new(0) }; }'),('NUM_THREADS.store(num_threads, std::sync::atomic::Ordering::Relaxed);','NUM_THREADS.set(num_threads);'),('NUM_THREADS.load(std::sync::atomic::Ordering::Relaxed)','NUM_THREADS.get()'))

patch('src/vulkan_backend/mod.rs',('.find_memory_type(req.memory_type_bits, unified)', '''.find_memory_type(req.memory_type_bits, unified)
            .filter(|&i| !cfg!(target_os="windows") || self.mem_props.memory_heaps[self.mem_props.memory_types[i as usize].heap_index as usize].size>=3*1024*1024*1024u64)
            .or_else(|| (0..self.mem_props.memory_type_count).find(|&i| {
                let t=self.mem_props.memory_types[i as usize];
                (req.memory_type_bits & (1<<i))!=0 && t.property_flags.contains(host) && !t.property_flags.contains(vk::MemoryPropertyFlags::DEVICE_LOCAL)
            }))'''))
(root/'.cargo').mkdir(exist_ok=True)
(root/'.cargo/config.toml').write_text('[patch.crates-io]\nxn = { path = "xn-local" }\n')

# Some virtual x86 CPUs expose F16C without OS support for AVX registers.
src=next(cache.glob('*/half-2.7.1'))
dest=root/'half-local'
if not dest.exists():shutil.copytree(src,dest)
patch('src/binary16/arch.rs',('if is_x86_feature_detected!("f16c") {','if is_x86_feature_detected!("avx") && is_x86_feature_detected!("f16c") {'))
with (root/'.cargo/config.toml').open('a') as f:f.write('half = { path = "half-local" }\n')

