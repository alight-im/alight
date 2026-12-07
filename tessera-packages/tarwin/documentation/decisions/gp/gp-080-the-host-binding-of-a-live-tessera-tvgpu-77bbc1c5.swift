import DocKit

/// DocKit conversion of `GP-080` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "GP-080 — The host binding of a live tessera.tvgpu lane resolves only exact byte spans from the…", path: "tarwin/decisions/gp/gp-080-the-host-binding-of-a-live-tessera-tvgpu-77bbc1c5")
enum DecisionGP080TheHostBindingOfALive77BBC1C5 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The host binding of a live `tessera.tvgpu` lane resolves only exact byte spans from the machine memory resolver; it never accepts a larger allocation and silently slices it. When registered image backing is larger than the tightly packed linear BGRA8 image, the first `width * height * 4` bytes are the image and later backing bytes are owned padding, not pixels. The binder opens only rings whose producer and consumer positions are both zero at binding; nonzero positions are work or corruption predating surface binding and must be failed or quarantined by the lane composition rather than reinterpreted as post-surface commands.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 22.5 requires exact allocation validation and MosaicDisplay.md permits backing byte count to exceed the linear image size, but neither says how host memory resolution reports a span or how padding is interpreted. Exact resolver results keep the device from extending authority beyond the accepted span, and tightly packed leading bytes are the only meaning of linear BGRA8 without a stride field. Rejecting nonzero positions is fail-closed because the first command before a surface registration is inadmissible; accepting it in a newly bound surface lane would invent the missing target the contract forbids. `TvGpuDeviceLaneBindingTests` covers exact presentation execution, oversized backing, aliasing, missing memory and pre-surface ring work refusal.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1269, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
