# TRFS journal

`TRFSJournal` is the crash-consistency substrate of the TRFS v1 storage
protocol (Tarwin section 20.3 and the Publication rules of
`tessera-packages/tessera/roadmap/TRFS.md`). TRFS does not have a separate
write-ahead log: its journal is the append-only transaction plus the two
alternating anchors. This package implements that protocol exactly and
independently of namespace records so kernel composition and conformance can
exercise it directly.

Implemented pieces:

- exact 4 KiB anchor encoding, checksum validation and two-anchor recovery;
- rejection of I/O failure as neither blank nor torn media, and of every
  checksum-valid malformed anchor;
- generation selection with the append-only high-water-mark ordering proof;
- ordered publication: transaction sectors, terminal flush, durable write of
  the other anchor, acknowledgement;
- writer fencing after a failed or uncertain flush/anchor publication;
- append-only committed-sector admission, including rewrite of only
  unreachable failed-transaction tail sectors and the bounded, mount-bound
  mutability of committed reserved extents;
- deterministic power-cut injection before or after numbered writes, flushes
  and durable writes, including lost completions after a device operation may
  have reached media.

The package uses caller-owned storage and performs no heap allocation in its
library target. It does not choose keys, encryption or a digest primitive for
media; its fixed SHA-256 is the TRFS v1 anchor checksum. Data and metadata
authentication remains the record layer's responsibility through the head
verification callback.

Host tests cover power loss on both sides of every write/flush/anchor
boundary, torn anchors without relying on 4 KiB atomicity, uncertain durable
writes, rewrite of uncommitted tail sectors, backward high-water rejection,
reserved-extent bindings and scale behavior. `TRFSJournalScaleBenchmarkTests`
shows recovery reads exactly two sectors independent of volume size/history
and committed-sector admission cost does not scan history.
`check-embedded.sh` compiles the library as allocation-free Embedded Swift for
aarch64, x64 and rv64 without linking or booting a kernel.
