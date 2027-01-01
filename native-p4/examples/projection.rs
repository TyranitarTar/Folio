//! Run via cargo run --release --example projection -- <model.safetensors>
use xn::{Backend,Tensor,vulkan_backend::Device};
fn main()->anyhow::Result<()>{
    let mut f=std::fs::File::open(std::env::args().nth(1).unwrap())?;
    use std::io::{Read,Seek,SeekFrom};
    let mut n=[0;8];f.read_exact(&mut n)?;
    let len=u64::from_le_bytes(n);
    anyhow::ensure!(len<16_000_000);
    let mut hdr=vec![0;len as usize]; f.read_exact(&mut hdr)?;
    let meta:serde_json::Value=serde_json::from_slice(&hdr)?;
    let spec=&meta["flow_lm.transformer.layers.0.linear1.weight"];
    anyhow::ensure!(spec["dtype"]=="F32" && spec["shape"]==serde_json::json!([4096,1024]));
    f.seek(SeekFrom::Start(8+len+spec["data_offsets"][0].as_u64().unwrap()))?;
    let mut buf=vec![0;4096*1024*4];f.read_exact(&mut buf)?;
    let weights:Vec<f32>=buf.chunks_exact(4).map(|b|f32::from_le_bytes(b.try_into().unwrap())).collect();
    let dev=Device::new(0)?;
    let w=Tensor::from_vec(weights,(4096,1024),&dev)?.t()?;
    let mut reference=Vec::new();
    for m in [1usize,2,4] {
        let x=Tensor::from_vec((0..m*1024).map(|i|(i%1024)as f32/1024.).collect(),(m,1024),&dev)?;
        let result=x.matmul(&w)?.to_vec()?;
        if m==1{reference=result.clone()}
        let delta=result.iter().zip(reference.iter().cycle()).map(|(x,y)|(x-y).abs()).fold(0f32,f32::max);
        anyhow::ensure!(delta<0.001 && result.iter().all(|v|v.is_finite()));
        let mut timings=vec![];
        for _ in 0..5{
            let start=std::time::Instant::now();
            for _ in 0..40{std::hint::black_box(x.matmul(&w)?);}
            dev.synchronize()?;
            timings.push(start.elapsed().as_secs_f64()*1e6/(m*40)as f64);
        }
        timings.sort_by(f64::total_cmp);
        println!("batch {m} median {:.1} us/row, error {delta}",timings[2]);
    }
    Ok(())
}
