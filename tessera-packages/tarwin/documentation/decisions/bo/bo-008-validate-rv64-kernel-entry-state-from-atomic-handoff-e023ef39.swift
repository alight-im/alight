import DocKit

/// DocKit conversion of `BO-008` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "BO-008 — Validate RV64 kernel-entry state from atomic handoff evidence: entry is supervisor or…", path: "tarwin/decisions/bo/bo-008-validate-rv64-kernel-entry-state-from-atomic-handoff-e023ef39")
enum DecisionBO008ValidateRv64KernelEntryStateFromE023EF39 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Validate RV64 kernel-entry state from atomic handoff evidence: entry is supervisor or hypervisor-extended supervisor, `satp` is zero for bare translation, `sstatus.SIE` is clear, `a0` equals the independently established boot hart ID, `a1` equals the aligned TBIB physical address, and the TBIB physical address is 4,096-aligned. Other-hart stopping remains the separate inventory/evidence check.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin §6.6 names these exact RV64 entry registers. Privilege, register and boot-hart identity cannot be derived from memory contents, so the boot path must supply atomic entry evidence; validation nevertheless fails closed rather than treating later mutable state as proof.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1015, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
