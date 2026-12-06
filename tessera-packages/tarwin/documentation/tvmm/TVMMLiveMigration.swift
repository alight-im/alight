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
        Revision-one migration streams carry RAM and device control state. They do not silently carry local disk contents or virtio-pmem backing memory. The snapshot-backed adapters therefore refuse a shape with snapshot disks or the fixed virtio-pmem device bit. Such a machine requires an explicit shared-storage or storage-transfer composition; treating its backing bytes as if they had moved would create a different machine rather than migrate the original one. This refusal is a correctness boundary, not a suggestion that those machines are unimportant.
        """#)

        DocText("Ownership order").docHeading(1).tocID("ownership-order")

        DocText(#"""
        After admission, precopy runs while the guest runs. Dirty passes are the embedder's convergence policy, but their bitmaps must remain cumulative after an interrupted pass. Terminal stop emits the final dirty pages, exactly one memory-finish frame and then CPU and required-device records in canonical order. Every emission is definite: transport acceptance advances the migration position, while pre-send backpressure consumes neither the migration sequence nor the confidential transport sequence.
        """#)

        DocText(#"""
        The destination does not run what it receives. It becomes prepared only after complete memory coverage and the finished stopped-state stream. Prepared proves installation; the source's commit record is emitted only when its checkpoint commits with source fencing and durable-decision evidence; destination acceptance of that authenticated commit is the atomic ownership move. A lost acknowledgement after commit is not an abort. Retirement waits for the destination's acknowledged durable decision.
        """#)

        DocText("Evidence and remaining boundary").docHeading(1).tocID("evidence-boundary")

        DocText(#"""
        Host tests pin the admission wire byte-for-byte, malformed and trailing-input refusal, compatibility decision order, single-answer machine binding, exact memory and stopped-state installation, refusal of disk and persistent-memory shapes, page-run splitting above the one-megabyte migration payload bound and one complete confidential migration from admission through retirement. The tests use real migration receivers, authentication, encryption and sequence ownership rather than comparing transcripts alone.
        """#)

        DocText(#"""
        This is still the monitor's migration machinery, not a production cloud migration service. Tessera's host control plane must supply authenticated host identities, exporter secrets, durable decision storage, fencing enforcement, machine construction and network streams. Shared or replicated storage migration remains an explicit composition gap, and live guest evidence on physical machines remains separate conformance evidence. What the implementation now closes locally is the previous gap between wire-level migration pieces and machine-shaped installation: the admitted machine plan, snapshot-compatible access surface and confidential endpoint composition have one exact contract.
        """#)
    }
}
