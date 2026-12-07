import DocKit

/// DocKit conversion of `VM-071` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "VM-071 — tvmm's rv64 machine answers VS-mode ecall with the SBI 2.0 base, HSM and system-reset extensions.", path: "tarwin/decisions/vm/vm-071-tvmm-s-rv64-machine-answers-vs-mode-ecall-70e5c72a")
enum DecisionVM071TvmmSRv64MachineAnswersVs70E5C72A {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        tvmm's rv64 machine answers VS-mode `ecall` with the SBI 2.0 base, HSM and system-reset extensions. Base answers use the architectural a0/a1 error-value pair; the implementation identity is the implementation-specific ASCII value `TVMM` (`0x54564d4d`), never another registered implementation's number, and the machine CSR values are the always legal zero. Probe answers yes exactly for base, HSM and SRST. At cold boot every boot hart is present but only hart zero is started; HART_START accepts only a present stopped hart whose entry is inside executable guest memory at least halfword-aligned, starts it through the vCPU backend before publishing the started state, and answers ALREADY_STARTED for a running hart. HART_STOP stops only the calling hart and does not return when accepted; HART_GET_STATUS answers the exact started/stopped state by direct indexed lookup. HART_SUSPEND, timer, fence, IPI and every other extension return NOT_SUPPORTED rather than approximating a contract tvmm has not implemented. SRST accepts only the architectural shutdown, cold-reboot and warm-reboot types and none/system-failure reasons with zero upper halves; shutdown latches shutdown, cold and warm reboot latch reset with the exact type and reason, and no call can continue the pre-reset machine until the machine owner completes reset. Reset returns hot-added harts to present-but-stopped and secondary boot harts to their boot-time stopped state.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 5 makes SBI 2.0 part of the rv64 platform and section 6.6 says secondary harts start through SBI HSM, while section 23.3 gives the VMM the VS-mode `ecall` exit without saying which SBI extensions the reference machine owns. Base and probe are required for a guest even to discover HSM, and shutdown/reset are the power-control counterpart of aarch64 PSCI. The HSM/SRST rules are the architecture's own; where the specification leaves implementation identity and machine shape open, claiming a registered implementation would be false, zero machine IDs are explicitly legal, and starting secondary harts stopped is the boot contract rather than an invented power state. Because system reset has no architectural return register state, the honest atomic boundary is the machine-wide terminal latch plus the owner's completed reset, not an invented error value. Unsupported extensions fail closed because an incorrect timer, fence, suspend or IPI answer is worse than none.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 316, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
