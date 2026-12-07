import DocKit

/// DocKit conversion of `HV-021` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "HV-021 — VirtualCpu.getRegisters/setRegisters name three sets.", path: "tarwin/decisions/hv/hv-021-virtualcpu-getregisters-setregisters-name-three-sets-set-0-d176f7c2")
enum DecisionHV021VirtualcpuGetregistersSetregistersNameThreeSetsD176F7C2 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `VirtualCpu.getRegisters`/`setRegisters` name three sets. Set 0 is the integer bank. Set 1 is the program state, two words (program counter, flags word): arm64 ELR_EL2/SPSR_EL2 restricted to AArch64 EL0t, EL1t and EL1h with no reserved bit; x64 RIP/RFLAGS with bit 1 set, no reserved bit and no virtual-8086; rv64 `sepc` and a word whose bit 8 selects VS-mode or VU-mode. Set 2 is one word, the completion value of the exit the vCPU is stopped on. An MMIO load, scalar port input or system-register read exit leaves a pending load: the VMM writes the value to set 2 and the next `run` applies the kernel-decoded width, sign extension and target register and steps past the instruction; `run` without a supplied value is refused. Stores, port output, hypercalls and wait exits only step past the instruction. Writing set 1 abandons the pending completion. An unknown set is feature-unavailable.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 23.3 gives `getRegisters(set)` without naming sets, and says MMIO exits are "decoded by the kernel on x64". A VMM cannot start a vCPU without setting its program counter, and cannot complete a decoded load itself without re-decoding the instruction; keeping completion in the kernel uses the decode once and never exposes instruction lengths or hypervisor privilege to the VMM
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1571, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
