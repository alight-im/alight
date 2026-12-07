import DocKit

/// DocKit conversion of `DV-047` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "DV-047 — SR-IOV enablement validates the exact NumVFs-specific geometry after First VF Offset…", path: "tarwin/decisions/dv/dv-047-sr-iov-enablement-validates-the-exact-numvfs-specific-74d02653")
enum DecisionDV047SrIovEnablementValidatesTheExact74D02653 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        SR-IOV enablement validates the exact NumVFs-specific geometry after First VF Offset and VF Stride are reread: TotalVFs is nonzero, InitialVFs never exceeds TotalVFs and equals it without VF migration, a non-migrating enable never exceeds InitialVFs, First VF Offset is nonzero, VF Stride is nonzero for more than one VF, arithmetic beyond the 16-bit requester space or an alias with the PF or another VF fails closed, every VF must fit the trusted inclusive subordinate bus window, and each required VF BAR must be page-aligned with non-overflowing exact capacity for the whole count. The system page-size word is the smallest one-hot supported size not below the host page; every nonzero architected page bit is preserved, with bit n naming 2^(n + 12) bytes. NumVFs is written before VF Enable/VF Memory Space Enable, the composition waits the architected 100 ms after enabling, and child nodes are published only in ascending VF order.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        DeviceKit §10.1 says a PF driver may enable virtual functions and that they become nodes, but does not define geometry validation, page-size selection or publication ordering. SR-IOV makes offset and stride dependent on NumVFs, so reusing geometry across counts would be unsound; exact requester validation is required because DMA, interrupts and VM assignment are keyed by requester. The one-hot smallest-usable page rule is the PCIe mechanism, while deterministic publication keeps reproduction and conformance evidence exact.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1155, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
