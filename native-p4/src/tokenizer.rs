use std::sync::Arc;
use anyhow::Result;
pub struct Tokenizer(sentencepiece_rs::SentencePieceProcessor);
impl Tokenizer {
pub fn load(_:usize,path:&str,_:&str)->Result<Self>{Ok(Self(sentencepiece_rs::SentencePieceProcessor::open(path)?))}
pub fn encode(&self,text:&str)->Result<Vec<u32>>{Ok(self.0.encode_to_ids(text)?.into_iter().map(|x|x as u32).collect())}
pub fn decode(&self,ids:&[u32])->Result<String>{Ok(self.0.decode_ids(&ids.iter().map(|x|*x as usize).collect::<Vec<_>>())?)}
}
pub struct SharedTokenizer(pub Arc<Tokenizer>);

impl ptts::Tokenizer for SharedTokenizer {
    fn encode(&self, text: &str) -> xn::Result<Vec<u32>> {
        self.0
            .encode(text)
            .map_err(|e| xn::Error::msg(format!("{e:#}")))
    }

    fn decode(&self, tokens: &[u32]) -> xn::Result<String> {
        self.0
            .decode(tokens)
            .map_err(|e| xn::Error::msg(format!("{e:#}")))
    }
}
