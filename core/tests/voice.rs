//! The core's voice-note cut against Android's Java original (VoiceCut + SileroVad): the expected values
//! below are what the Java code produces for the same clip (4.48 s of speech with a 1.2 s pause, 16 kHz,
//! 16-bit), and the core must produce the same samples bit for bit.

use piko_core::voice;

fn fnv(b: &[u8]) -> u64 {
    b.iter().fold(0xcbf29ce484222325u64, |h, &x| (h ^ x as u64).wrapping_mul(0x100000001b3))
}

fn floats(v: &[f32]) -> Vec<u8> {
    v.iter().flat_map(|x| x.to_le_bytes()).collect()
}

#[test]
fn cut_matches_the_java_original() {
    let weights = std::fs::read(concat!(env!("CARGO_MANIFEST_DIR"), "/../patches/src/main/resources/twitter/voice/silero_vad_v6.bin"))
        .expect("silero weights");
    let vad = voice::Vad::load(&weights).expect("weights parse");
    let pcm: Vec<f32> = include_bytes!("voice_short16.pcm")
        .chunks_exact(2)
        .map(|c| i16::from_le_bytes([c[0], c[1]]) as f32 / 32768.0)
        .collect();
    assert_eq!(fnv(&floats(&vad.probabilities(&pcm))), 0xfdf523731a7bfb7c, "speech probabilities differ from Java");
    let r = voice::cut(&vad, &pcm, 16000);
    assert_eq!(r.kept, vec![[0.0, 2.0], [3.15, 4.482875]]);
    assert_eq!(r.segments, vec![[0.0, 2.0, 0.0], [3.15, 4.482875, 1.992]]);
    assert_eq!(r.pcm.len(), 53198);
    assert_eq!(fnv(&floats(&r.pcm)), 0x46381bb6a3b47b91, "cut samples differ from Java");
    assert!((r.before - 4.482875).abs() < 1e-12 && (r.after - 3.324875).abs() < 1e-12);
}

#[test]
fn resample_round_trip_lengths() {
    let x = vec![0.25f32; 22050];
    assert_eq!(voice::resample(&x, 22050, 16000).len(), 16000);
    assert_eq!(voice::resample(&x, 22050, 48000).len(), 48000);
    assert!(voice::splice(&x, 22050, &[], &mut Vec::new()).is_empty());
}
