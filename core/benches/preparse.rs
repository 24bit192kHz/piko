//! Times one response pass (the decision cost that replaced the per-entry
//! reflection walk). Run: cargo bench --bench preparse
use criterion::{criterion_group, criterion_main, Criterion};
use piko_core::{config::Config, engine::Engine};

fn bench(c: &mut Criterion) {
    let bodies: Vec<(&str, Vec<u8>)> = ["response-0.json", "response-2.json", "response-4.json"]
        .iter()
        .map(|f| (*f, std::fs::read(format!("tests/{f}")).unwrap()))
        .collect();
    for (name, body) in &bodies {
        let mut group = c.benchmark_group("pre_parse");
        group.throughput(criterion::Throughput::Bytes(body.len() as u64));
        group.bench_function(*name, |b| {
            b.iter(|| {
                let mut engine = Engine::new(Config::initial(), None);
                engine.pre_parse(body)
            })
        });
        group.finish();
    }
}

criterion_group!(benches, bench);
criterion_main!(benches);
