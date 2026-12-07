import DocKit

/// DocKit conversion of `GP-048` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "GP-048 — The position of a process GPU address space in the reservation of Appendix A.2 is drawn…", path: "tarwin/decisions/gp/gp-048-the-position-of-a-process-gpu-address-space-b22947b1")
enum DecisionGP048ThePositionOfAProcessGpuB22947B1 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The position of a process GPU address space in the reservation of Appendix A.2 is drawn by `GpuAddressReservations` (`tarwin-gpu/Sources/TarwinGPU/AddressReservation.swift`), one table per process. `reserve` takes a word of the kernel's generator and uses its low 24 bits to choose among 2^24 positions spaced evenly, by the largest multiple of the table's granule that leaves room for the requested size at every position; the reservation is the first free range at or above the drawn position and, when none reaches the end of the region, the first free range of the region. A size that would leave fewer than 2^24 positions is refused. Bases and sizes are multiples of one granule per table, a power-of-two multiple of the CPU page. The reservation yields the `GpuAddressSpaceGeometry` of the address space; it is released by the kernel after that space has retired. A shared-virtual space takes no reservation: its addresses are the process's own mappings (GP-043).
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 13.9 gives the GPU address space 24 bits and says the kernel draws, and Appendix A.2 gives the region, but neither says how a draw becomes a position or what happens when a process has several address spaces. Spacing by the request's own size uses the whole region, as section 7.6 does for the kernel image's 2^18 positions; the first-free-range rule is the one TW-034 gives ordinary mappings, so a taken position neither fails nor needs a second draw. Refusing an oversize request keeps the entropy a guarantee. One granule makes a free range fit exactly when it is long enough, which lets the table answer from a per-subtree largest gap in logarithmic time.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2432, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
