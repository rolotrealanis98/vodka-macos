//! Generate local DXIL inputs for tools/macos/metal-lighting.m.
//! Run in a fresh output directory with the shader container directory as argument.
use std::{env, fs, io::Write, path::PathBuf};

fn main() -> Result<(), Box<dyn std::error::Error>> {
    let dir = PathBuf::from(env::args_os().nth(1).ok_or("expected container directory")?);
    larp_shader::emit::set_host_metal(true);
    larp_shader::emit::set_host_max_wave(32);
    for hash in ["495c6013589afd60", "5c9d6316a51968c5", "0ea6fac38d096770"] {
        let container = fs::read(dir.join(hash))?;
        if &blake3::hash(&container).to_hex()[..16] != hash {
            return Err(format!("wrong shader container for {hash}").into());
        }
        let shader = larp_shader::emit::translate(&container)?;
        let mut file = fs::File::create_new(format!("{hash}.dxil"))?;
        file.write_all(&shader.dxil)?;
        println!("{hash}: {} bytes", shader.dxil.len());
    }
    Ok(())
}
