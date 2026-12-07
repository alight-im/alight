import DocKit

/// DocKit conversion of `LT-035` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "LT-035 — probeAttach(probe:image:hook:point:maps:) (65544…", path: "tarwin/decisions/lt/lt-035-probeattach-probe-image-hook-point-maps-65544-libtessera-fc9b7b14")
enum DecisionLT035ProbeattachProbeImageHookPointMapsFC9B7B14 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `probeAttach(probe:image:hook:point:maps:)` (65544, `libtessera/Sources/LibTesseraNative/Probes.swift`) sends seven words in the argument block: the `Probe` resource handle, the hook family (1 to 11, the kernel's `ProbeHook`), the hook point, the address and length of the signed image, and the address and count of the map handles in manifest order, and answers the handle of the Probe object, whose last close detaches (PR-028). An empty image, hook point zero, more than 64 maps, an invalid map handle and one map named twice are refused before the kernel is entered. `ProbeRingReader` is the reading end of a ring map over the memory the probe's service shares with the kernel: it acquires the published head, copies the oldest record out whole, then releases the tail, entering the kernel never. A head behind what was read, or more than a capacity ahead of it, abandons the ring for good, as the kernel's `ProbeRingConsumer` does. It accepts only shapes the kernel makes: a power-of-two capacity from 64 to 65,536, records of at most 256 bytes, storage of exactly capacity times record size.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 27.4 rule 2 says what an attachment needs and section 27.2 rule 3 that rings reach user space, but neither gives the call's words or how a ring is read, and no kernel provider decodes the call yet. The words are the arguments of the kernel's `attachSignedProbeImage` that a caller can supply; the rest (module identity, architecture, train, CPU count, quota) the kernel knows itself. The local refusals are the ones `ProbeAttachment.attach` makes from the same facts, and the count bound keeps the kernel from reading past the caller's array. The trace service drains rings continuously, so a call per record would cost more than the probe that wrote it; copying before releasing means the kernel can never overwrite a record being read, and distrusting the head keeps a damaged ring from turning into reads outside its storage.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2207, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
