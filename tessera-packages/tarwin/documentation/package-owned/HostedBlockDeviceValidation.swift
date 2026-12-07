import DocKit

/// Operator and validation contract converted from `tessera-packages/tarwin/tarwin-block/hosted/tarwin-block-hosted/README.md`.
///
/// The conversion preserves the source prose, tables, links and command blocks as DocKit markdown nodes and
/// represents lower-level headings as typed DocKit headings. The first markdown heading is represented by the
/// page title. No source statement is intentionally summarised or dropped. The markdown original is retained as
/// source evidence while the remaining package-owned markdown inventory is reconciled.
@DocPage(title: "Hosted block device (H4)", path: "tarwin/validation/hosted-block-device")
enum HostedBlockDeviceValidation {
    static let content: [DocNode] = DocContentBuilder.build {
        DocMarkdown(#"""
        Tessera.app storage for Tarwin running in macOS user space (TarwinHosted.md
        HS-011, section 12 piece H4). Regular Swift on macOS and Linux.

        - `HostedBlockDevice`: one sparse disk image under
          `~/Library/Application Support/Tessera/Disks/`, 4096-byte blocks.
          `create` never reuses a file (O_EXCL), `open` refuses symlinks and sizes
          that are not whole blocks, and an exclusive `flock` keeps a second tarwind
          out. Creation synchronizes the image's parent directory as well as the
          image and sidecar contents. When that entry durability cannot be
          committed, creation fails closed and removes the new files.
          `flush` is `F_FULLFSYNC`; `discard`/`zero` punch holes so the image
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
          An image created with `zoneBlocks` is a zoned device and carries a second
          `<image>.zones` sidecar. That sidecar is fixed geometry plus two
          generation-checksummed copies of every zone record, so a power loss can
          tear at most the copy being replaced and the older acknowledged state
          survives. Zone records carry the empty/open/closed/full condition and the
          zone-relative write pointer and the durable zone model. On the default
          host-managed model, writes, FUA writes, write-zeroes and atomic writes
          are sequential within one zone, never cross a zone boundary and
          implicitly open an empty or closed zone. An explicitly created host-aware
          image accepts the same write-like operations anywhere in a zone, including
          conventional rewrites of a full zone;
          a write that begins at the pointer still advances it, while a conventional
          write away from the pointer leaves the pointer unchanged and only opens
          the zone implicitly. In both models finish moves the pointer to the end
          and reset zeroes the zone for reuse, and no write crosses a zone boundary.
          The image is synchronized before a pointer or condition transition is
          committed, so durable control state cannot claim non-durable data. If a
          host-managed completion is lost after the pointer advanced, the
          scheduler's byte-exact replay ends at the pointer; the hosted device
          compares the payload with the medium and acknowledges only identical
          bytes without moving the pointer twice, while a different rewrite is
          still refused. Host-aware replay is an ordinary idempotent rewrite behind
          the advanced pointer and needs no payload comparison edge. The model is
          written in version 2 of the sidecar header; version 1 headers predate it
          and are reopened as host-managed rather than changing existing images.
          Zone-management operations are idempotent when their
          result is already the zone state. Discard is not advertised on zoned
          hosted media: reset is the zone reuse operation. Zoned support is a
          hosted medium model for integration and conformance, not evidence of a
          physical host-managed drive behind the image.
        - `HostedBlockDriver`: serves `TarwinBlockWire` requests (read, write, FUA,
          flush, discard, zero, zone, atomic) against the image. tarwind passes the request, its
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
          Its `registration(queueCount:queueDepth:)` is the canonical control-plane
          shape for the fanout a composition wires: media geometry and features come
          from the same validated limits the driver enforces, so a scheduler built
          through `BlockDeviceRegistration.makeQueue` or `makePortQueue` cannot drift
          into a feature or geometry the service would refuse.
        - `HostedBlockService`: one synchronous worker behind a request/completion
          ring pair. It pops at most one request, serves it and publishes exactly one
          completion. If the completion ring is full after the media operation, the
          completion is retained and retried before another request is popped, so
          backpressure neither drops nor duplicates a terminal reply. Wake obligations
          for the request producer and completion consumer are returned separately.
        - `HostedBlockRingService`: the same hosted media backend bound to the
          canonical `BlockDriverRingPair` of `TarwinBlockDriver` rather than to
          endpoints injected one pump at a time. Endpoint roles, epoch/queue identity,
          malformed-record containment and exactly-once completion retention are
          properties of the object, so new production wiring should prefer it;
          `HostedBlockService` remains for endpoint-injection tests and custom
          compositions. Its `drain` serves a caller-bounded batch per scheduling turn
          and returns the canonical ring accounting, while `pump` preserves the
          legacy single-step wake shape.
        - `HostedBlockRingSetService`: the multi-queue production binding. It derives
          one registration from the hosted driver's media limits and the composition's
          queue geometry, binds exactly that shape to `BlockDriverRingSet` and serves
          every registered lane through bounded round-robin drains. Its completion-only
          drain retries retained replies without consuming a request or starting media
          work, which is the recovery/backpressure path for a stopped synchronous
          driver. Pair order, epoch equality and malformed-record containment are
          therefore object invariants rather than wiring conventions.
        - `HostedBlockRestartableRingSetService`: the production restart composition
          for the same multi-queue hosted backend. It binds the media driver to
          `BlockDriverSyncService` rather than the raw fanout, so draining is a
          lifecycle transition: once it starts, a drain is completion-only and cannot
          consume scheduler-owned work as new media. `drainCompletions` is also the
          serving-time completion-consumer wake path: it publishes retained
          exactly-once replies without consuming a request, starting media work or
          changing lifecycle state. Exact drain evidence is followed
          by replacement lane pairs at the next epoch under the immutable registered
          geometry; wrong lane order, count or epoch stays on the dying instance and
          machine reset/IOMMU revocation remain the embedding worker's proof. This is
          the binding new hosted multi-queue compositions should use; the immutable
          ring-set binding remains for compositions that explicitly own restart
          themselves.

        `HostedLoopbackTests` wires the real pieces together the way a booted
        composition does: the in-kernel `BlockQueue` scheduler is constructed from
        the serving driver's canonical registration, publishes into one end of a
        real ring pair, the hosted service serves the other end against a real
        sparse image and completions return to the scheduler through `finish`.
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
        stale-epoch completions of either queue refused. `HostedDriverFanoutTests`
        uses the bound multi-queue service rather than manually repeated endpoint
        wiring: distinct writes through two lanes land byte-exactly in one image,
        round-robin service shares continuous load, and a completion-only recovery
        drain publishes retained exactly-once evidence without consuming the next
        request. `HostedRestartableRingSetTests` wires the production restartable
        binding against real rings and the sparse image: valid queued work cannot
        become new media after draining starts, retained old-epoch completions are
        published before replacement, wrong replacement epochs and lane counts are
        refused, a second drain/replacement cycle advances exactly once more, and the
        kernel scheduler's byte-exact replay reaches the replacement at the next
        epoch, writes the same byte range idempotently and retires through exactly
        one accepted completion. `HostedZoneTests` exercises
        the zoned medium itself: durable state across close/open, sequential write
        pointer advancement, byte-exact lost-completion replay without a double
        advance, refusal of gaps, rewrites and cross-zone writes, write-zero
        pointer accounting and finish/reset reuse. The host-aware cases prove the
        model survives close/open into registration, conventional writes away from
        the pointer are accepted without advancing it, sequential writes still
        advance it, closed zones implicitly reopen and version-1 metadata remains
        host-managed while reserved version-2 bytes fail closed.
        `HostedZoneRecoveryTests` proves
        the sidecar's power-loss contract against the real files: a torn newest
        record copy falls back to the older acknowledged state and the control
        plane keeps accepting mutations, a torn older copy costs nothing, both
        copies torn — or a torn header, a truncated file, a foreign file or a
        symlink at the sidecar path — fail closed rather than strip the image's
        zoned identity, the newer generation wins regardless of copy index and a
        write pointer outside its zone is not a valid copy however intact its
        checksum. `HostedZoneLoopbackTests` wires
        the same zoned device through the real scheduler, ring pair and service,
        proving zone actions arrive in their payload state, a full zone refuses a
        wire-shaped write, reset returns it to empty and the zone can then be
        written sequentially again. Its restart loopbacks drop the first epoch's
        completion after the media operation reached durable state, then prove the
        replayed sequential write is acknowledged at the same write pointer without
        advancing it twice and the replayed zone action carries the same action
        byte-exactly before the medium's idempotent control state accepts it.
        `HostedIommuLoopbackTests`
        puts the hosted IOMMU beneath that same scheduler/wire/service composition:
        write sources are device-read pages, read destinations are device-write
        pages, a read offered a read-only destination completes unsupported with the
        unit's permission fault and unchanged client memory, and split-vector and
        atomic writes gather through the unit in exact byte order.

        The package lives one level down (`hosted/tarwin-block-hosted/`) so its
        SwiftPM identity does not clash with the other `hosted/` packages.
        Run `swift test` here.
        """#)

        // tarwin-operator-conversion-source-end
    }
}
