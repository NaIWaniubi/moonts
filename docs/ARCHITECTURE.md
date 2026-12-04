# Architecture

MoonTS is split into a pure MoonBit core and thin native/WASM adapters.

- `src/core` owns series identity, labels, time-partitioned chunks, append/select/range, retention and downsampling.
- `src/codec` implements varints, CRC-32, delta-of-delta timestamp encoding, XOR float encoding, snapshots and WAL frames.
- `src/promql` parses and evaluates the documented PromQL subset.
- `cmd/main` is the only native filesystem boundary; `src/web` exposes a stateless JSON protocol for the browser lab.

The crash-recovery invariant is that a WAL frame is usable only after its checksum and length validate. Recovery stops at the first invalid frame and never exposes a partial sample. Snapshot replacement is atomic from the reader's perspective.
