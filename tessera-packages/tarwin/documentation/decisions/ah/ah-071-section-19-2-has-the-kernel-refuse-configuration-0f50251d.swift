import DocKit

/// DocKit conversion of `AH-071` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AH-071 — Section 19.2 has the kernel refuse configuration writes that alter ACS, and section…", path: "tarwin/decisions/ah/ah-071-section-19-2-has-the-kernel-refuse-configuration-0f50251d")
enum DecisionAH071Section192HasTheKernel0F50251D {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Section 19.2 has the kernel refuse configuration writes that alter ACS, and section 19.4 item 4 allows peer-to-peer DMA only where "the platform's ACS and IOMMU configuration keep the transfer isolated"; neither says what a hosted hierarchy does with a device's own request, and the hosted PCI hierarchy had no extended configuration space, so enumeration that reads and enables access control found nothing and nothing depended on what it wrote. Hosted functions have extended configuration space (`tarwin-arch-hosted/Sources/TarwinArchHostedMachine/PCIExpressIsolation.swift`): ports state the access control services capability with all five controls unless the test builds them with fewer, a function of a multi-function device can state the two redirect controls, an endpoint the address translation, page request and process address space capabilities, and a control bit is held only where it is implemented and cleared by the reset that clears the function. `HostedPCIFunction.request` routes a memory request of the function's own hop by hop: sibling functions of a device without request redirect reach each other inside the device; a downstream port without request redirect hands the request to the sibling port whose window holds the address; a redirected request that arrives at a port without upstream forwarding is an unsupported request rather than one handed back down; source validation and translation blocking stop a request at the first port that enforces them; whatever reaches the root complex is returned with its requester identifier for the test to take to the IOMMU unit, which the root complex always consults. Completion redirect is a held bit with no data path of its own, and egress control and direct translated peer-to-peer are not offered.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        A kernel's isolation groups and its refusal of ACS writes are only testable against a hierarchy in which leaving a control off has the consequence it has on hardware (a peer's registers written without the IOMMU seeing it); defaulting ports to the full capability keeps existing hierarchies isolatable, and building one without it is how a test proves the kernel then groups the functions together. A request walks only the ports above its source (`testARequestDoesNotGrowWithTheHierarchy`).
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2079, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
