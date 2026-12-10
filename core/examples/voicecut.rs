//! voicecut <silero_vad_v6.bin> <mono f32 LE file> <sample rate> <out prefix>
//! Writes <prefix>.r16 (16 kHz input), .probs, .cut (f32 LE) and .kept, the files the Java reference
//! (VoiceCut/SileroVad) writes, so the two can be compared byte for byte.
use piko_core::voice;
use std::io::Write;

fn read(path: &str) -> Vec<f32> {
    std::fs::read(path).unwrap().chunks_exact(4).map(|c| f32::from_le_bytes(c.try_into().unwrap())).collect()
}

fn write(path: String, x: &[f32]) {
    std::fs::write(path, x.iter().flat_map(|v| v.to_le_bytes()).collect::<Vec<u8>>()).unwrap();
}

fn main() {
    let a: Vec<String> = std::env::args().collect();
    let vad = voice::Vad::load(&std::fs::read(&a[1]).unwrap()).expect("weights");
    let pcm = read(&a[2]);
    let sr: u32 = a[3].parse().unwrap();
    let p16 = voice::resample(&pcm, sr, 16000);
    let probs = vad.probabilities(&p16);
    let t = std::time::Instant::now();
    let r = voice::cut(&vad, &pcm, sr);
    eprintln!("cut {:.2}s -> {:.2}s in {:?}", r.before, r.after, t.elapsed());
    write(format!("{}.r16", a[4]), &p16);
    write(format!("{}.probs", a[4]), &probs);
    write(format!("{}.cut", a[4]), &r.pcm);
    let mut w = std::fs::File::create(format!("{}.kept", a[4])).unwrap();
    for k in &r.kept {
        writeln!(w, "{:?} {:?}", k[0], k[1]).unwrap();
    }
    for s in &r.segments {
        writeln!(w, "S {:?} {:?} {:?}", s[0], s[1], s[2]).unwrap();
    }
    writeln!(w, "before {:?} after {:?}", r.before, r.after).unwrap();
}
