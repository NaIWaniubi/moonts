# Testing and benchmark methodology

Run `moon check --deny-warn` and `moon test -j 1` from the repository root. The native CLI is built with `moon build --target native --release cmd/main`; the browser core is built with `bash web/build.sh`.

External correctness uses Prometheus `promtool` fixtures. Crash recovery is exercised by forced process termination and torn/CRC-corrupted WAL frames. Mutation tests cover truncated chunks and malformed frames. The million-point benchmark reports ingestion throughput, compression ratio and query p95; it does not claim disk-sync throughput.
