import DocKit

/// DocKit conversion of `BO-075` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "BO-075 — The boot-test kernel of the QEMU boot runs reads PCR 8 and PCR 9 of the SHA-256 bank…", path: "tarwin/decisions/bo/bo-075-the-boot-test-kernel-of-the-qemu-boot-d69fdb85")
enum DecisionBO075TheBootTestKernelOfTheD69FDB85 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The boot-test kernel of the QEMU boot runs reads PCR 8 and PCR 9 of the SHA-256 bank from the TPM itself, with one `TPM2_PCR_Read` over the TIS FIFO window (`TPMFIFO`, `matchesFirmwarePCRs`), and fails the boot unless they equal what the event log it was handed replays to from the reset value (`replayMeasuredPCR`). It finds the window from the handoff: in a device tree, the node compatible with `tcg,tpm-tis-mmio`; under ACPI, the fixed 32-bit memory range of the DSDT device whose hardware ID is `MSFT0101`, reached through the FADT, because the TPM2 table of a FIFO interface carries no register address. A handoff that names no TPM fails the check.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        BO-074 showed that the log is about the boot set, not that the registers hold what the log says; section 6.4's measurement is the extension of the register, and a loader that wrote the log without extending, or extended something else, passed every run. Replaying from the reset value also requires that nothing but tarboot's two events reached PCR 8 and 9 before the kernel, which is what section 6.4 assigns those registers to. The DSDT is searched for the ID and the descriptor rather than interpreted: this is a test kernel on one known machine, and the kernel proper reads the TPM through its own ACPI code.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1762, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
