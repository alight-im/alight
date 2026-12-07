import DocKit

/// DocKit conversion of `VM-015` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "VM-015 — tvmm virtio-fs currently implements the transport boundary, not a host filesystem or a…", path: "tarwin/decisions/vm/vm-015-tvmm-virtio-fs-currently-implements-the-transport-boundary-8fb3b278")
enum DecisionVM015TvmmVirtioFsCurrentlyImplementsThe8FB3B278 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        tvmm virtio-fs currently implements the transport boundary, not a host filesystem or a DAX window: queue zero is hiprio, queues one through the immutable nonzero `num_request_queues` are equivalent request queues, and the optional notification queue/feature is absent. The tag is nonempty valid UTF-8 of at most 36 bytes with no embedded NUL and is read-only. Sessions implement FUSE protocol 7.34 exactly; older minors receive EPROTO rather than an incompatible 7.31+ response layout, while newer minors negotiate down to 34. Every INIT independently selects little- or big-endian wire order and a reINIT destroys the previous VM-scoped session only after the complete new frame and output capacity preflight. `FUSE_MAP_ALIGNMENT` is masked off because no shared-memory region zero is published. Normal requests are validated as one complete header-plus-payload frame and delegated to a picker-grant-scoped folder service as typed node/handle operations, never host paths. `.wait` is definite pre-operation backpressure and retains the descriptor head for a device-loop retry. INTERRUPT, FORGET and BATCH_FORGET have exact one-way payload shapes and complete with used length zero only after service acceptance; a service error cannot be silently dropped and breaks the queue instead.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 24.3 requires virtio-fs with picker-granted host folders and DAX windows, while virtio 1.3 leaves the notification feature and DAX window optional and does not choose tvmm's protocol minor, resource bounds or starvation ownership. Publishing no shared-memory capability is preferable to advertising a window that is not yet composed; masking the corresponding FUSE flag keeps the driver on the always-required READ/WRITE path. The one-way hiprio behavior is required by Linux's device-readable-only submissions. Since those messages carry no error reply, fail-closed transport breakage is the only definite response that cannot lose lookup ownership. A 1 MiB request bound matches the package-wide pinned-I/O limit and keeps transport cost proportional to the frame rather than session history.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1215, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
