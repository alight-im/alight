import DocKit

/// DocKit conversion of `BO-072` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "BO-072 — Section 5.1's rv64 row \"AIA (Ssaia, IMSIC, APLIC)\" names an extension and two platform controllers.", path: "tarwin/decisions/bo/bo-072-section-5-1-s-rv64-row-aia-ssaia-90406789")
enum DecisionBO072Section51SRv64Row90406789 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision and rationale").docHeading(1).tocID("decision-and-rationale")

        DocMarkdown(#"""
        Section 5.1's rv64 row "AIA (Ssaia, IMSIC, APLIC)" names an extension and two platform controllers. The discovery snapshot (AR-011, BO-041) says what a hart implements and has no word for the controllers, so tarboot reads them as separate evidence for each hart, `RV64InterruptEvidence` (`tarwin-boot/Sources/TarwinBoot/RV64InterruptEvidence.swift`), and `admitRV64ProcessorEvidence` takes it beside the snapshot: a hart has AIA only with Ssaia, an interrupt file and a wired domain. The snapshot's format is unchanged. In a device tree (`treeRV64InterruptEvidence`) the hart has an interrupt file when exactly one enabled `riscv,imsics` node routes, in `interrupts-extended`, to the handle of the hart's own `riscv,cpu-intc` child with cause 9 (supervisor external); a machine-level IMSIC left in the tree routes with cause 11 and does not count. A wired domain is an enabled `riscv,aplic` node whose `msi-parent` is that IMSIC node's handle; an APLIC in direct delivery mode (no `msi-parent`) or one sending to another level's IMSIC does not count, because Tarwin takes wired interrupts as messages through the hart's file. Two IMSIC nodes routing the supervisor cause to one hart, one node naming the hart twice, two local controllers under a hart, or two nodes under the IMSIC's handle give no evidence. In ACPI (`madtRV64InterruptEvidence`) the hart has an interrupt file when its enabled RINTC structure carries a non-empty IMSIC region and the MADT's one IMSIC structure has supervisor identities; a wired domain is an APLIC structure with sources and zero interrupt delivery controllers, the table's statement of message delivery. `firmwareRV64InterruptEvidence` picks the source as `firmwareRV64ProcessorEvidence` does. Each reducer is passes over the description, independent of the number of harts. The evidence is only as true as the description, which comes from the verified chain; tarboot does not touch the controllers' registers to confirm it.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1759, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.

        The markdown row has one populated cell after its identifier, so the conversion does not invent a boundary between decision and reason.
        """#)
    }
}
