use criterion::{black_box, criterion_group, criterion_main, Criterion, Throughput};
use haru_model::{editor, graph, markdown, writing};

fn documents(c: &mut Criterion) {
    let body = "# 하루 🌱\n- [ ] Prepare [note](haru-notes://note/a)\n~~~rust\nfn main() {}\n~~~\n"
        .repeat(120);
    let row = serde_json::json!({"body":body});
    let mut group = c.benchmark_group("documents");
    group.throughput(Throughput::Bytes(body.len() as u64));
    group.bench_function("outline", |b| {
        b.iter(|| writing::headings(black_box(&body)))
    });
    group.bench_function("spans", |b| b.iter(|| editor::spans(black_box(&body))));
    group.bench_function("links", |b| {
        b.iter(|| markdown::links(black_box(&body)).count())
    });
    group.bench_function("references", |b| {
        b.iter(|| graph::references(black_box(&row)))
    });
    group.finish();
}
criterion_group!(benches, documents);
criterion_main!(benches);
