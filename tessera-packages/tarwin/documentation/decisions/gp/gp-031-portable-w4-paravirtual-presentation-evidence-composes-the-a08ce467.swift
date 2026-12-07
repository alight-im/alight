import DocKit

/// DocKit conversion of `GP-031` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "GP-031 — Portable W4 paravirtual-presentation evidence composes the kernel-side TarwinGPU…", path: "tarwin/decisions/gp/gp-031-portable-w4-paravirtual-presentation-evidence-composes-the-a08ce467")
enum DecisionGP031PortableW4ParavirtualPresentationEvidenceComposesA08CE467 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Portable W4 paravirtual-presentation evidence composes the kernel-side TarwinGPU memory, context, DMA/IOMMU, doorbell and queue-pair proofs with TvGpu's negotiated wire transport inside the TvGpuGuest test target. The production TvGpuGuest target remains independent of TarwinGPU internals; the integration is conformance composition, not a user-space driver dependency on kernel implementation state. It verifies the same work-interval deadline and a charged driver-worker slice alongside execution through the rings, compositor-visible pixels, distinct rendered/released ownership and fault-injected position regression, while still not claiming a booted guest, physical scanout or deadline latency measurement.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Ember.md section 30 requires the paravirtual-GPU exit to use the actual tessera.tvgpu contract with output verified by the compositor path, but does not specify how hosted conformance evidence is assembled. Keeping the dependency test-only preserves the driver contract boundary, while one end-to-end composition catches integration mistakes that independent kernel-composition and wire-transport tests cannot. The narrower portable software backend is exact for the negotiated MosaicDisplay profile; broader claims remain native or boot evidence rather than being silently inferred.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1304, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
