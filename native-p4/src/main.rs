fn main()->anyhow::Result<()>{
 let args:Vec<_>=std::env::args().collect();
 let vk=args.get(2).map(|s|s=="vk").unwrap_or(false);
 let engine=if vk {let (net,name)=folio_p4::Engine::vulkan(&args[1])?;eprintln!("{name}");net}
 else{folio_p4::Engine::new(&args[1],args[1].ends_with("nano"),4)?};
 for (i,name) in ["Freja","Soren"].iter().enumerate(){
 if i>0 && args.len()>3 {break;}
 let now=std::time::Instant::now();
 let pcm=engine.render(i,if args.len()>3 {"Hun læser videre."} else {"Solen var på vej ned over havet. Hun åbnede bogen og begyndte at læse."},&false.into())?;
 eprintln!("{name} {} samples in {:?}",pcm.len(),now.elapsed());
 std::fs::write(format!("{}/{name}.raw",args[1]),pcm.iter().flat_map(|x|x.to_le_bytes()).collect::<Vec<_>>())?;
 }
 Ok(())
}

