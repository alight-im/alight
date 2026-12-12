# TRFS journal

`TRFSJournal` is the crash-consistency substrate of the TRFS v1 storage
protocol (Tarwin section 20.3 and the Publication rules of
`tessera-packages/tessera/roadmap/TRFS.md`). TRFS does not have a separate
write-ahead log: its journal is the append-only transaction plus the two
alternating anchors. This package implements that protocol exactly and
independently of namespace records so kernel composition and conformance can
exercise it directly.

Implemented pieces:

- exact 4 KiB anchor encoding, checksum validation and two-anchor recovery,
  including the formatter's sole generation-one empty-head/tail-two shape;
- rejection of I/O failure as neither blank nor torn media, and of every
  checksum-valid malformed anchor;
- generation selection with the append-only high-water-mark ordering proof;
- ordered publication: transaction sectors, terminal flush, durable write of
  the other anchor, acknowledgement;
- writer fencing after a failed or uncertain flush/anchor publication;
- append-only committed-sector admission, including in-place revision of an
  index node only inside the active transaction's unreachable append run,
  rewrite of only unreachable failed-transaction tail sectors, and the bounded,
  mount-bound in-place I/O of committed reserved extents (which remains
  available to a writer fenced by a later failed publication, as TRFS
  requires). A later mount opens an extent only through the record layer's
  exact proof that the selected head names it, receiving a fresh mount-bound
  lease rather than inheriting the dead mount incarnation's capability;
- authenticated demand reads that validate the backward-reference bound and
  scrub the whole output page on media failure or digest mismatch, so a failed
  read cannot disclose even a prefix;
- mount-and-generation mutation epochs for writeback state, so forking the
  same digest or reopening after an uncertain flush cannot revive an old
  mutable writer;
- exact whole-extent advisory discard for a committed reserved extent owned
  by the active mount, including a writer fenced by a later failed
  publication, without weakening the rule that snapshot or metadata sectors
  below the committed high-water mark are never discarded;
- deterministic power-cut injection before, during or after numbered writes,
  flushes, durable writes and advisory discards, including torn sector
  prefixes and lost completions after a device operation may have reached
  media.

The package uses caller-owned storage and performs no heap allocation in its
library target. The library is compiled with strict memory safety: raw sector
buffers enter only through explicitly unsafe media, codec and committer
boundaries whose contracts state the needed lifetime, width, ownership and
non-retention invariants. The committer encapsulates its scratch storage,
while the power-cut wrapper exposes scratch replacement only as an explicitly
unsafe fault-injection property. It does not choose keys, encryption or a
digest primitive for media; its fixed SHA-256 is the TRFS v1 anchor checksum
and sector-reference digest. Data and metadata chain validation remains the
record layer's responsibility through the head verification callback. A mount
incarnation token is supplied by the caller, which must never reuse it for a
later mount of the same volume; the journal compares tokens exactly and does
not invent a random or machine-global namespace for them.

Host tests cover power loss on both sides of every write/flush/anchor
boundary, torn anchors without relying on 4 KiB atomicity, uncertain durable
writes, rewrite of uncommitted tail sectors, backward high-water rejection,
reserved-extent bindings and scale behavior. `TRFSJournalScaleBenchmarkTests`
shows recovery reads exactly two sectors independent of volume size/history,
committed-sector, reservation, extent-opening and extent-discard admission
cost does not scan history, and reserved-slot I/O cost does not grow with
extent length or history.
`check-embedded.sh` compiles the library as allocation-free Embedded Swift for
aarch64, x64 and rv64 without linking or booting a kernel.
