import DocKit

/// DocKit conversion of `DV-037` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "DV-037 — PCIe ConfigSpace accepts byte, word and double-word accesses only at natural alignment…", path: "tarwin/decisions/dv/dv-037-pcie-configspace-accepts-byte-word-and-double-word-e93904ef")
enum DecisionDV037PcieConfigspaceAcceptsByteWordAndE93904EF {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        PCIe `ConfigSpace` accepts byte, word and double-word accesses only at natural alignment inside the architected 4 KiB extended configuration space. The wrapper performs no capability interpretation or filtering policy of its own; the kernel-mediated backend applies Tarwin §19.2's trusted-enumeration write filter and returns refusals unchanged.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin §19.2 fixes the security filter but DeviceKit §9.2 does not define the client-visible access shape. Width-and-alignment validation is the narrowest portable contract. Keeping policy solely in the kernel prevents a user-space wrapper update or compromise from weakening BAR, bus-number, ACS or IOMMU-control protection.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1145, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
