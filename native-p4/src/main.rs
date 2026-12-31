fn main()->anyhow::Result<()>{
 let args:Vec<_>=std::env::args().collect();
 let engine=folio_p4::Engine::new(&args[1],args[1].ends_with("nano"),4)?;
 for (i,name) in ["Freja","Soren"].iter().enumerate(){
 let now=std::time::Instant::now();
 let pcm=engine.render(i,"Solen var på vej ned over havet. Hun åbnede bogen og begyndte at læse.",&false.into())?;
 eprintln!("{name} {} samples in {:?}",pcm.len(),now.elapsed());
 std::fs::write(format!("{}/{name}.raw",args[1]),pcm.iter().flat_map(|x|x.to_le_bytes()).collect::<Vec<_>>())?;
 }
 Ok(())
}
