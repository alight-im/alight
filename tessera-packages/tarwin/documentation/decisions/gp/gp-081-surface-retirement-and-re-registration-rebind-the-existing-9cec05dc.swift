import DocKit

/// DocKit conversion of `GP-081` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "GP-081 — Surface retirement and re-registration rebind the existing tessera.tvgpu service lane…", path: "tarwin/decisions/gp/gp-081-surface-retirement-and-re-registration-rebind-the-existing-9cec05dc")
enum DecisionGP081SurfaceRetirementAndReRegistrationRebind9CEC05DC {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Surface retirement and re-registration rebind the existing `tessera.tvgpu` service lane rather than destroying its rings, doorbell, interrupt or lane-wide serial ordering. `TvGpuSoftwareSurface.rebind`, `TvGpuSoftwareDeviceLane.rebindSurface` and `TvGpuDeviceLaneBinding.rebindServiceLane` admit only a fresh registration of the same client, context, compositor and lane epoch whose exact backing resolves in machine memory and whose dimensions match its trusted grant. Rebinding is refused while any frame, compositor copy or retained completion of the old registration remains, because the wire receipt carries no registration generation; the lane-wide monotonic serial state is deliberately preserved across the rebind.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        MosaicDisplay.md makes a re-registration a new registration rather than continuation and requires retirement only after no frame using the image is outstanding, but does not say whether the lane object itself ends. Ending the lane would discard ordering state the profile keeps per queue and force clients through fresh negotiation for an ordinary surface replacement; rebinding only after every old-registration receipt and pixel use is gone preserves exact ownership without giving the new registration ambiguous credit for old evidence. `TvGpuDeviceLaneBindingTests` covers execution after rebind, compositor mismatch refusal, refusal while frame evidence is retained and preservation of serial ordering.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2736, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
