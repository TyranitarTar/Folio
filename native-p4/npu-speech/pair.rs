use xn::ModuleT as _;
type Hook=fn(usize,&[f32],&[f32])->Result<Vec<f32>>;
pub static SPAN:std::sync::OnceLock<Hook>=std::sync::OnceLock::new();
pub static COUNT:std::sync::atomic::AtomicUsize=std::sync::atomic::AtomicUsize::new(0);

impl<Q: BackendQ> StreamingTransformer<Q> {
    pub fn paired(&self, x:&Tensor<Q::T,Q::B>, a:&mut StreamingTransformerState<Q::T,Q::B>, b:&mut StreamingTransformerState<Q::T,Q::B>, n:usize)->Result<Tensor<Q::T,Q::B>>{
        let hook=SPAN.get().unwrap();
        let mut rows=[x.clone(),x.clone()];
        
        let mut ropes=Vec::new();
        for state in [&*a,&*b] {
            let LayerAttentionState::FlowLm(cache)=&state.layer_states[0] else {xn::bail!("Expected FlowLM")};
            ropes.push(RotaryEmbedding::new(self.head_dim,cache.current_end,1,self.max_period,x.device())?);
        }
        let mut qkv:Option<[Tensor<Q::T,Q::B>;2]>=None;
        for i in 0..=n {
            let l=&self.layers[i];
            let AttentionKind::FlowLm(att)=&l.self_attn else {xn::bail!("Wrong transformer")};
            let mut input=Vec::with_capacity(2048);
            let mut skip=Vec::with_capacity(2048);
            for (j,state) in [&mut *a,&mut *b].into_iter().enumerate(){
                let LayerAttentionState::FlowLm(cache)=&mut state.layer_states[i] else {xn::bail!("Wrong cache")};
                let p=match &qkv{
                    Some(pair)=>pair[j].clone(),
                    None=>att.in_proj.forward(&l.norm1.forward(&rows[j])?)?,
                };
                let z=att.raw_attention(&p,&ropes[j],cache,None)?;
                if i<n{
                    input.extend(z.to_vec()?.into_iter().map(|t|t.to_f32()));
                    skip.extend(rows[j].to_vec()?.into_iter().map(|t|t.to_f32()));
                }else{
                    let r=rows[j].add(&att.out_proj.forward(&z)?)?;
                    let h=l.linear1.forward(&l.norm2.forward(&r)?)?;
                    rows[j]=r.add(&l.linear2.forward(&gelu_tanh(&h)?)?)?;
                }
            }
            if i<n {
                let v=hook(i,&input,&skip)?;
                if v.len()!=8192 || !v.iter().all(|t|t.is_finite()){xn::bail!("Bad accelerator output")}
                let row=|k:usize,w:usize| Tensor::from_vec(v[k..k+w].iter().map(|t|Q::T::from_f32(*t)).collect::<Vec<_>>(),(1,1,w),x.device());
                rows=[row(0,1024)?,row(1024,1024)?];
                qkv=Some([row(2048,3072)?,row(5120,3072)?]);
            }
        }
        for i in n+1..self.layers.len(){
            for (j,state) in [&mut *a,&mut *b].into_iter().enumerate(){
                rows[j]=self.layers[i].forward(&rows[j],&ropes[j],&mut state.layer_states[i],None)?;
            }
        }
        Tensor::cat(&[&rows[0],&rows[1]],0)
    }
}
