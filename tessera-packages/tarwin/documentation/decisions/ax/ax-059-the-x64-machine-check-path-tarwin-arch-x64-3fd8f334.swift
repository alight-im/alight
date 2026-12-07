import DocKit

/// DocKit conversion of `AX-059` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AX-059 — The x64 machine-check path (tarwin-arch-x64/Sources/TarwinArchX64/MachineCheck.swift)…", path: "tarwin/decisions/ax/ax-059-the-x64-machine-check-path-tarwin-arch-x64-3fd8f334")
enum DecisionAX059TheX64MachineCheckPathTarwin3FD8F334 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The x64 machine-check path (`tarwin-arch-x64/Sources/TarwinArchX64/MachineCheck.swift`) is the live side of section 18.5: enabling, reading and acknowledging the banks, classifying a record, and the outcome for the interrupted program. (1) A CPU is configured only when CPUID reports MCE and MCA and `IA32_MCG_CAP` names 1 to 32 banks; enabling writes all ones to `IA32_MCG_CTL` (where present) and to every `IA32_MCi_CTL`, claims the corrected-error interrupt of each bank no other CPU already owns (a bank whose `IA32_MCi_CTL2` already has the enable bit is shared and left alone, unless the caller says this CPU owned it before a suspend; a firmware threshold is kept, otherwise 1), turns on local machine checks only where firmware locked its consent in `IA32_FEATURE_CONTROL`, and sets CR4.MCE last, reading it back. No status register is cleared at enable: a record latched before or across reset is read by the first poll. (2) A record is read as status, then address and miscellaneous only where the status vouches for them, then status again; one that keeps changing is returned without address or miscellaneous. Acknowledging writes zero only while the status still equals the one acted on. (3) Classes follow Intel's software error recovery: PCC, an uncorrected error on a CPU without recovery support, an action-required record that overflowed and an unsignaled record with AR are fatal; corrected and unsignaled uncorrected (UCNA) records belong to the poll or the corrected-error interrupt and a machine check leaves them in the bank; signaled records (SRAO, SRAR) belong to the machine check and the poll leaves them. (4) A record is a memory error only by its architectural code: the memory-controller codes for corrected and UCNA records, memory scrubbing and L3 explicit writeback for SRAO, data load and instruction fetch for SRAR. A corrected cache or bus error is reported and acknowledged without counting against any page. An uncorrected memory error is survived only when its page is located (address and miscellaneous valid, a physical address exact to the page) and the caller says only user mappings hold it; anything else is fatal. (5) On AMD a signaled uncorrected error is always fatal, and deferred or poisoned records are memory errors only in the banks the caller proved to be memory controllers. (6) The interrupted program resumes when no record says it used damaged data and the restart bit is set; a user thread that used it, or that cannot be restarted, ends; the kernel continues only at the fixup of the user-copy access it was executing (section 10.3), and otherwise panics. `IA32_MCG_STATUS` is cleared last. `tests/MachineCheckProbe` takes injected machine checks through the package's exception path on QEMU.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 18.5 states the policy and section 18.4 that a kernel fault is an expected copy fault or a panic; neither names the registers. The package had the per-record policy (`CorrectedMemory.swift`) but nothing that enabled a bank, read one or decided what a vector 18 means for the interrupted program, so on a real machine no memory error would ever have been seen. The ownership test on `IA32_MCi_CTL2` is the SDM's shared-bank discovery; clearing statuses at enable would lose the errors that caused the last reset. Recovery is limited to codes whose containment the SDM defines; guessing at a model-specific code would turn a kernel memory error into a survived one. AMD's address formats are per bank type and need SMCA decoding the caller has to prove, so the port fails closed there. A machine check in kernel mode is not otherwise recoverable because the kernel has no other access whose failure it is prepared for.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2683, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
