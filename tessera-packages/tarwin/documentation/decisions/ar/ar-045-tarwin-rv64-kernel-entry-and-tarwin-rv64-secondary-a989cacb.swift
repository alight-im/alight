import DocKit

/// DocKit conversion of `AR-045` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AR-045 — tarwin_rv64_kernel_entry and tarwin_rv64_secondary_entry clear sstatus.SUM before any…", path: "tarwin/decisions/ar/ar-045-tarwin-rv64-kernel-entry-and-tarwin-rv64-secondary-a989cacb")
enum DecisionAR045TarwinRv64KernelEntryAndTarwinA989CACB {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `tarwin_rv64_kernel_entry` and `tarwin_rv64_secondary_entry` clear sstatus.SUM before any other kernel code, beside the existing interrupt masking and senvcfg LPE and SSE; only the user-copy primitives set SUM, around a single access. The rv64 port applies nothing at trap entry for section 25.8: RVA23S64 defines no branch-predictor or return-stack control, so an rv64 CPU's row in the mitigation table (`tarwin-security`, matched on the `RvMachineIdentity` this package reads through SBI) can only admit or refuse the model.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 6.7 lists the features each CPU enables first; SUM is rv64's counterpart of PAN and SMAP and firmware's value for it is not part of the section 6.6 entry state. Sections 18.4 and 25.8 require the CPU's mitigations at entry, and the architecture provides no instruction to apply. `tests/KernelEntryProbe` enters with SUM and interrupt enables set and checks the hart's state at the bootstrap; on an emulator without senvcfg its harness steps over exactly that write.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1734, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.

        The identifier AR-045 appears 2 times in the markdown ledger; this is occurrence 2 in source order, preserved as a distinct row.
        """#)
    }
}
