import DocKit

/// DocKit conversion of `MM-068` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "MM-068 — Kernel entitlement bit 8 is tessera.driver, matching the §25.4 authority index with bit…", path: "tarwin/decisions/mm/mm-068-kernel-entitlement-bit-8-is-tessera-driver-matching-4f58e026")
enum DecisionMM068KernelEntitlementBit8IsTessera4F58E026 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Kernel entitlement bit 8 is `tessera.driver`, matching the §25.4 authority index with bit zero as the first valid entitlement. `Memory.create(Contiguous)` and `Memory.setCachePolicy` require exactly that bit after executable/job intersection; any other nonzero entitlement mask is NotEntitled. The valid kernel mask is therefore bits 0...8 plus the upper Ember policy bits.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        LibTessera names `tessera.driver` but no kernel bit assignment. The existing kernel entitlement authorities already occupy indexes 0 through 7, so index 8 is the next exact authority; testing any nonzero mask would let unrelated network or scheduling authority create DMA memory and change cache attributes.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 734, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
