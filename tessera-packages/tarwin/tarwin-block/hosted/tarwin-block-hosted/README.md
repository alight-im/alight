# Hosted block device (H4)

Tessera.app storage for Tarwin running in macOS user space (TarwinHosted.md
HS-011, section 12 piece H4). Regular Swift on macOS and Linux.

- `HostedBlockDevice`: one sparse disk image under
  `~/Library/Application Support/Tessera/Disks/`, 4096-byte blocks.
  `create` never reuses a file (O_EXCL), `open` refuses symlinks and sizes
  that are not whole blocks, and an exclusive `flock` keeps a second tarwind
  out. `flush` is `F_FULLFSYNC`; `discard`/`zero` punch holes so the image
  stays sparse. An image created with an atomic unit also carries a
  write-ahead journal in a `<image>.journal` sidecar: one unit-sized
  aligned write is crash-atomic (journaled, committed, copied, then
  cleared, with an interrupted commit replayed exactly once at the next
  open). The sidecar ends in an immutable identity trailer separate from
  the rewriteable transaction header, so a regular foreign file of a
  plausible size cannot pose as a torn journal. Version-1 sidecars without
  that trailer are admitted only through their intact checksummed header,
  recovered and then migrated in place, with an interrupted migration
  retried at the next open; unauthenticated fragments fail closed.
  Transactions through that one sidecar are serialized even when concurrent
  hosted workers write disjoint units, and a foreign or unreadable sidecar
  fails a read-write open rather than silently downgrading the image to one
  without atomic writes. The raw image stays byte-for-byte the guest-visible
  medium; the journal is host-internal crash-consistency state.
- `HostedBlockDriver`: serves `TarwinBlockWire` requests (read, write, FUA,
  flush, discard, zero, atomic) against the image. tarwind passes the request, its
  private vector snapshot and a `map` that returns pinned host memory for
  each granted range, including the vector list; the driver validates shape,
  directions and pairwise-disjoint vectors before DMA-copying. A driver bound
  to a `HostedBlockDma` moves client memory through that device-DMA unit,
  in the hosted composition the hosted IOMMU, rather than dereferencing the
  validation evidence, so exact device-read/device-write authority and
  invalidation behaviour decide whether memory is reached. Vector
  boundaries may split image blocks: block-aligned requests use direct I/O
  or bounded whole-block DMA staging, while split requests preserve the
  vector list's byte order through one-block staging. Atomic writes gather
  their vectors in logical order into one contiguous unit and complete
  through the device's journal, durable before the completion is published.
  `serveRecord` is the wire boundary: it decodes
  snapshots and validates the vector elements (reserved words included) once,
  and only then touches data. A malformed record has no trusted identity and
  returns no completion. A refused range fails the request. Flushing
  read-only media is a successful no-op because no write can be outstanding.
- `HostedBlockService`: one synchronous worker behind a request/completion
  ring pair. It pops at most one request, serves it and publishes exactly one
  completion. If the completion ring is full after the media operation, the
  completion is retained and retried before another request is popped, so
  backpressure neither drops nor duplicates a terminal reply. Wake obligations
  for the request producer and completion consumer are returned separately.

`HostedLoopbackTests` wires the real pieces together the way a booted
composition does: the in-kernel `BlockQueue` scheduler publishes into one
end of a real ring pair, the hosted service serves the other end against a
real sparse image and completions return to the scheduler through `finish`.
It checks byte-exact write/flush/read round-trips, QoS bypass visible in
wire order, and restart replay under a new epoch with stale-epoch
completions refused. `HostedQosLoopbackTests` puts the production process
ceiling projection and authenticated port submission in front of the same
wire: a ceiling-capped interactive request is published as utility work
behind the low-class lane, a ceiling update admits later interactive work
in wire order, completions retire through the completion port, and removing
the process projection authenticates no further request. The same loopback
restarts the driver with a stamped write in flight and one pending behind
the low-class lane: the replayed wire records carry exactly the classes
stamped at submission even with the process projection removed before
recovery (replay never re-authenticates), each payload grant is resolved
again under the new epoch, the old driver's late epoch-1 completion is
refused and both operations retire through the completion port against the
real image. `HostedMultiQueueLoopbackTests` wires the same composition the
way section 20.1 shapes a multi-queue device: one ring pair and one worker
per hardware queue over a shared image. It proves a queue saturated to its
depth never holds back another queue's issue or completion, that the wire
records of each ring carry their own queue field, that a completion offered
to the wrong queue's `finish` is refused with the operation kept in flight,
and that a driver restart replays each in-flight operation on the queue its
command names under the new epoch — never migrated across ring pairs — with
stale-epoch completions of either queue refused. `HostedIommuLoopbackTests`
puts the hosted IOMMU beneath that same scheduler/wire/service composition:
write sources are device-read pages, read destinations are device-write
pages, a read offered a read-only destination completes unsupported with the
unit's permission fault and unchanged client memory, and split-vector and
atomic writes gather through the unit in exact byte order.

The package lives one level down (`hosted/tarwin-block-hosted/`) so its
SwiftPM identity does not clash with the other `hosted/` packages.
Run `swift test` here.
