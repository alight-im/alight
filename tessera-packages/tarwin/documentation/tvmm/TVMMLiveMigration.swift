import DocKit

/// Conceptual architecture for TVMM live-migration machine admission and
/// stopped-machine installation.
@DocPage(title: "TVMM live migration", path: "tarwin/tvmm/live-migration")
enum TVMMLiveMigration {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText(#"""
        Live migration is not a memory copy followed by a hopeful restart. It is one ownership transfer made up of machine admission, iterative memory precopy, terminal stop-and-copy, exact stopped CPU and device state, source fencing, durable commit evidence and retirement. TVMM implements those as separate small boundaries and then composes them so no layer has to trust a caller's recollection of another layer's state.
        """#)

        DocText("Machine admission").docHeading(1).tocID("machine-admission")

        DocText(#"""
        Admission happens before migration keys or data streams exist. The source offers one canonical `TVMH` machine offer on Tessera's already authenticated host control channel. The offer embeds a `TVMI` immutable machine identity: architecture, RAM size and page shift, maximum guest CPU topology, exact guest feature mask, required-device mask, stopped-state format revision and the monitor's bounded opaque machine-creation configuration. The present CPU population is carried beside the identity because hot-plug changes the shape of the migration transfer, not which machine is being moved.
        """#)

        DocText(#"""
        The opaque configuration is not a loophole. It is how host-specific creation facts such as firmware selection, physical aperture layout, device backing identity and storage placement remain part of machine identity without pretending the portable migration layer can interpret every composer option. Two unlike configurations cannot collapse into one offer merely because their memory size and CPU count match.
        """#)

        DocText(#"""
        A destination evaluates admission in a fixed order: stopped-state revision, architecture, host intersection of the exact guest feature mask, and only then the destination machine composer. The composer is never asked to interpret a machine the host could not execute. Acceptance is a canonical `TVMD` answer bound to the SHA-256 machine identity; a source admission accepts one answer once and rejects an answer for another machine. The same machine identity then becomes the machine digest in migration key provisioning, so admission, HKDF transcript, TVMA authentication and confidential transport all name one machine rather than a loosely related set of parameters.
        """#)

        DocText("Stopped-machine access").docHeading(1).tocID("machine-access")

        DocText(#"""
        TVMM does not give live migration a second stopped-machine contract. Migration uses the same memory and opaque CPU/device state surface as snapshots. The source adapter reads exactly one guest page for each memory-frame request and forwards CPU or device state only for objects inside the admitted shape. The destination adapter validates page alignment and object indexes again at installation, even though the migration receivers have already authenticated and sequenced the frame, because that callback is the point where bytes become machine state.
        """#)

        DocText(#"""
        Revision-one memory and stopped-state streams carry RAM and device control state. They still do not silently carry local disk contents or virtio-pmem backing memory. TVMM now has an explicit `TVMT` storage-transfer stream for those objects: each object is identified by kind, machine disk index and exact byte count; nonzero extents come from host sparse-file evidence; zero coverage is explicit; writes are contiguous, bounded to one-megabyte frames and completed by per-object and stream finish records. A snapshot-backed adapter admits a disk or persistent-memory shape only when a `MigrationStoragePlan` accounts for exactly that shape. Treating backing bytes as if they had moved without that completed stream would create a different machine rather than migrate the original one.
        """#)

        DocText("Storage transfer order").docHeading(1).tocID("storage-transfer-order")

        DocText(#"""
        Storage migration is intentionally explicit composition rather than hidden copying. Admission still carries storage backing identity, sizes and placement in the opaque machine configuration, because those are machine-creation facts. After stop evidence makes the backing objects immutable, the source emits each object in canonical plan order. Host extent evidence determines data-versus-zero framing, but not correctness: the destination's completed coverage is exactly the object's byte count either way. Every accepted frame advances a small `(sequence, object ordinal, object offset)` frontier, so reconnect retransmission resumes at one exact byte position rather than scanning transfer history.
        """#)

        DocText(#"""
        The storage stream has its own TVMA stream label and shares the migration epoch and fresh authenticated channel. It is not memory, does not participate in dirty-page passes and cannot be transplanted into a memory or stopped-state position. Destination positions records advertise its exact frontier in a backwards-compatible extension: a storage-free machine keeps the original 32-byte positions payload, while a storage-bearing machine uses a 64-byte positions payload carrying sequence, object ordinal, object offset and finish evidence. The source uses that authenticated frontier to rewind uncertain emission after reconnect; the destination demultiplexes the storage stream into the same transfer session as memory and stopped state. Machine preparation is therefore a composition condition: RAM coverage, stopped-state finish and storage-stream finish must all be complete before the destination owns the stopped machine. Shared or replicated storage can satisfy that ownership condition without a byte copy, but only through the same explicit plan and completion evidence; omission remains failure rather than a convenient zero-length transfer.
        """#)

        DocText("Ownership order").docHeading(1).tocID("ownership-order")

        DocText(#"""
        After admission, precopy runs while the guest runs. Dirty passes are the embedder's convergence policy, but their bitmaps must remain cumulative after an interrupted pass. Terminal stop emits the final dirty pages, exactly one memory-finish frame and then CPU and required-device records in canonical order. Every emission is definite: transport acceptance advances the migration position, while pre-send backpressure consumes neither the migration sequence nor the confidential transport sequence.
        """#)

        DocText(#"""
        The destination does not run what it receives. It becomes prepared only after complete memory coverage, the finished stopped-state stream and, for a storage-bearing shape, the finished storage stream. Prepared proves installation; the source's commit record is emitted only when its checkpoint commits with source fencing and durable-decision evidence; destination acceptance of that authenticated commit is the atomic ownership move. A lost acknowledgement after commit is not an abort. Retirement waits for the destination's acknowledged durable decision.
        """#)

        DocText("Evidence and remaining boundary").docHeading(1).tocID("evidence-boundary")

        DocText(#"""
        Host tests pin the admission wire byte-for-byte, malformed and trailing-input refusal, compatibility decision order, single-answer machine binding, exact memory and stopped-state installation, legacy refusal of storage-bearing shapes when no storage plan is supplied, exact sparse disk and persistent-memory transfer, backpressure retransmission at the authenticated storage frontier, atomic receiver refusal, page-run splitting above the one-megabyte migration payload bound, storage-aware control positions in both canonical payload spellings, confidential endpoint demultiplexing and one complete confidential migration from admission through retirement. The tests use real migration receivers, authentication, encryption and sequence ownership rather than comparing transcripts alone.
        """#)

        DocText(#"""
        This is still the monitor's migration machinery, not a production cloud migration service. Tessera's host control plane must supply authenticated host identities, exporter secrets, durable decision storage, fencing enforcement, machine construction, network streams and the host backing read/extent/write closures for the storage stream. Live guest evidence on physical machines remains separate conformance evidence. What the implementation now closes locally is the previous gap between wire-level migration pieces and machine-shaped installation, including an exact storage-transfer composition for local disks and virtio-pmem rather than their previous blanket refusal.
        """#)
    }
}
