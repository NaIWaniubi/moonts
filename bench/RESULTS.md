# MoonTS benchmark evidence

## Environment

- Date: 2026-11-29
- CPU: AMD Ryzen 7 7435H, 8 cores / 16 logical processors
- OS: Windows 10.0.22631 x64
- MoonBit: 0.1.20261023 (3778465)
- Build: native release

## Reproduce

```bash
bash bench/run.sh 1000000
```

## Raw result

```json
{
  "points": 1000000,
  "series": 8,
  "chunks": 8336,
  "elapsed_seconds": 1.3946125,
  "points_per_second": 717045.0573187893,
  "compression_ratio": 2.9200053582098326,
  "query_p95_seconds": 0.0528951
}
```

## Interpretation

- 1,000,000 appended in-memory points across 8 label sets.
- 8,336 chunks; default chunk limit is 120 samples and 2-hour partitions.
- Compression ratio is raw `16 bytes/sample` divided by encoded chunk bytes. The workload is intentionally repetitive; real-world entropy changes this number.
- Query p95 is the 95th percentile of 100 full-range `select` calls over all 8 series.
- This benchmark measures the pure core, not disk sync throughput. The forced-kill WAL test separately measures crash recovery.

## Boundary

The benchmark does not claim Prometheus-level production throughput. It establishes a reproducible MoonBit baseline and a regression gate for this repository.
