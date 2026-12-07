import DocKit

/// DocKit conversion of `DV-062` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "DV-062 — PCIe shared virtual addressing is enabled only when the family requires it, and then…", path: "tarwin/decisions/dv/dv-062-pcie-shared-virtual-addressing-is-enabled-only-when-b3c15068")
enum DecisionDV062PcieSharedVirtualAddressingIsEnabledB3C15068 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        PCIe shared virtual addressing is enabled only when the family requires it, and then only when the function and its trusted platform path all expose ATS, PRI and PASID, ACS does not block translation, and the requested nonzero PRI allocation fits the function's exact outstanding-page-request capacity. The selected PASID width is the widest width both ends support. Enablement programs that width and enables PASID, allocates and enables PRI, and enables ATS last; teardown disables ATS first, then PRI and its allocation, then PASID. ATS use by any PASID remains forbidden until the kernel's `SvaDomain.bind` has installed that process page table in the IOMMU.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        DeviceKit §10.1 says ATS, PRI and PASID are enabled when a family needs shared virtual addressing, and Tarwin §13.12 binds process page tables to PASIDs, but neither document defines capability admission, width selection or feature ordering. Enabling ATS after the page-request and PASID machinery prevents a function from issuing translated traffic before the kernel can service or attribute it; reversing that order during teardown closes the same window. Choosing the widest common width avoids making the kernel PASID allocator depend on which device happened to bind first without ever exceeding either endpoint.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1170, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
