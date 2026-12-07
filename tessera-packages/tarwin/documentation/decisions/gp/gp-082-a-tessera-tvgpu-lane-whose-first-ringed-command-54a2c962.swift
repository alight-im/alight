import DocKit

/// DocKit conversion of `GP-082` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "GP-082 — A tessera.tvgpu lane whose first ringed command precedes any surface registration is…", path: "tarwin/decisions/gp/gp-082-a-tessera-tvgpu-lane-whose-first-ringed-command-54a2c962")
enum DecisionGP082ATesseraTvgpuLaneWhoseFirst54A2C962 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        A `tessera.tvgpu` lane whose first ringed command precedes any surface registration is bound to a terminal pre-surface service lane rather than a guessed target or a suspended queue. `TvGpuDeviceLaneBinding.openPreSurfaceServiceLane` admits only canonical fresh-lane ring evidence: no consumed command, at least one published command inside capacity, and no receipt history. `TvGpuPreSurfaceServiceLane` then copies at most that oldest command, validates only the wire identity needed for exact ownership, publishes or retains a phase-3 failure receipt for the named frame, and never executes it or consumes another command. Malformed wire bytes, the wrong lane epoch, ring-position corruption and doorbell misuse are transport corruption; doorbell access faults remain access-local.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        MosaicDisplay.md Device interface 1 requires a lane whose negotiation has no surface registered before its first command to fail that command as inadmissible rather than present to a guessed target, but does not choose the host composition or how much wire data may be interpreted without a trusted grant. The narrow terminal lane uses shared bytes only after the required private copy and only as frame identity, never as geometry, authority or execution evidence; stopping after one exact failure prevents later registrations from silently becoming the destination of work issued before they existed. `TvGpuDeviceLaneBindingTests` covers exact failure without execution, wrong-epoch and malformed-byte corruption, doorbell violation ownership, first-command-only consumption, reset ownership and ring reopening rules.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2970, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
