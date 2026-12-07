import DocKit

/// DocKit conversion of `GP-011` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "GP-011 — GPU translations require the backing byte selected by allocationOffset to be aligned to…", path: "tarwin/decisions/gp/gp-011-gpu-translations-require-the-backing-byte-selected-by-f7557466")
enum DecisionGP011GpuTranslationsRequireTheBackingByteF7557466 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        GPU translations require the backing byte selected by `allocationOffset` to be aligned to the address space's page granularity in the device-visible backing address space. System-memory validation checks both the Memory-object DMA offset and the I/O address after adding that offset; device-local validation checks the aperture base after adding it. Wrapping arithmetic is used only modulo the power-of-two page size, so apertures or I/O ranges near the top of the address space do not become aligned through overflow.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Ember.md sections 8 and 29.2 require memory backing and alignment validation but do not name the exact addresses that must align. Validating only the GPU virtual base would let an interior allocation subrange or DMA I/O address straddle a device page while the virtual range appeared canonical. Checking the backing and I/O addresses at composition keeps the invariant independent of family page-table details while leaving actual page-table programming to the driver.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1284, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
