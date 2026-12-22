//! CPU-only Metal-target DXIL preparation for previously stalled draws.
//! Read saved containers, never modify the active shader or driver cache.
use std::collections::{BTreeMap, BTreeSet};
use std::fs::{self, File};
use std::io::{BufReader, Read, Write};
use std::path::PathBuf;

fn main() -> Result<(), Box<dyn std::error::Error>> {
    let mut args = std::env::args_os().skip(1);
    let mut input = BufReader::new(File::open(args.next().ok_or("missing created-shaders.bin")?)?);
    let out = PathBuf::from(args.next().ok_or("missing fresh output directory")?);
    let mut wanted = BTreeSet::new();
    for id in args {
        let id = id.into_string().map_err(|_| "non-ASCII shader ID")?;
        if id.len() != 16 || !id.bytes().all(|b| matches!(b, b'0'..=b'9' | b'a'..=b'f')) {
            return Err("expected a 16-digit lowercase shader ID".into());
        }
        wanted.insert(id);
    }
    if wanted.is_empty() || wanted.len() > 128 {
        return Err("select 1 to 128 distinct shader IDs".into());
    }
    let mut header = [0; 8];
    input.read_exact(&mut header)?;
    if &header != b"VICPSHD1" {
        return Err("unexpected shader history format".into());
    }
    let mut body = Vec::new();
    let mut found = BTreeMap::new();
    loop {
        let mut length = [0; 4];
        if input.read(&mut length[..1])? == 0 {
            break;
        }
        input.read_exact(&mut length[1..])?;
        let size = u32::from_le_bytes(length) as usize;
        if size > 64 << 20 {
            return Err("invalid shader record length".into());
        }
        body.resize(size, 0);
        input.read_exact(&mut body)?;
        let hash = blake3::hash(&body).to_hex();
        let id = &hash[..16];
        if wanted.contains(id) {
            // Like runtime replay, retain the last complete record per ID.
            found.insert(id.to_owned(), std::mem::take(&mut body));
        }
    }
    if wanted.len() != found.len() {
        return Err(format!("only {}/{} shaders present", found.len(), wanted.len()).into());
    }
    larp_shader::emit::set_host_metal(true);
    larp_shader::emit::set_host_max_wave(32);
    fs::create_dir(&out)?;
    let mut subset = File::create_new(out.join("created-shaders.bin.part"))?;
    subset.write_all(&header)?;
    for (id, bytes) in &found {
        let shader = larp_shader::emit::translate(bytes).map_err(|e| format!("{id}: {e}"))?;
        if !shader.dxil.starts_with(b"DXBC") {
            return Err(format!("{id}: missing DXIL container").into());
        }
        File::create_new(out.join(format!("{id}.dxil")))?.write_all(&shader.dxil)?;
        subset.write_all(&(bytes.len() as u32).to_le_bytes())?;
        subset.write_all(bytes)?;
        println!("{id} {:?}: {} bytes", shader.stage, shader.dxil.len());
    }
    drop(subset);
    fs::rename(out.join("created-shaders.bin.part"), out.join("created-shaders.bin"))?;
    println!("Compiled {} unique shader inputs; driver PSOs require a device.", found.len());
    Ok(())
}
