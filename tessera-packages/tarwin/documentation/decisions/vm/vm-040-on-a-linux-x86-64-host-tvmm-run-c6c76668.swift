import DocKit

/// DocKit conversion of `VM-040` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "VM-040 — On a Linux x86-64 host tvmm run executes guests through the same native stack as on…", path: "tarwin/decisions/vm/vm-040-on-a-linux-x86-64-host-tvmm-run-c6c76668")
enum DecisionVM040OnALinuxX8664HostC6C76668 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        On a Linux x86-64 host `tvmm run` executes guests through the same native stack as on Tarwin, with the §23.3 call gate answered by KVM (`tvmm/Sources/TVMMLinux/KvmGate.swift`, `KvmCallGate`). The gate implements the HV-015 word contract: machine, memory-map, dirty-log, message-interrupt, vCPU, register-set 0 to 3, run and exit-request calls with the kernel's status codes, the creator-thread rule, the pending-load completion rule and the latched exit request. It differs from Tarwin's own provider where the host does: only x64 without nested or confidential mode is offered; KVM's in-kernel local APIC is the controller and only message interrupts (kind 1: address, data) are injected, line interrupts are unsupported; device assignment is unsupported; guest memory comes from the gate's `createMemory`, not a MemoryObject; a map must grant read; an unmap must cover whole earlier maps; the first dirty-log read of a range reports it all dirty; KVM does not name an MMIO load's target register; string port I/O is reported as such and the runtime faults it. An exit request reaches a vCPU blocked in the host kernel as a signal to its owner thread.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        A hosted gate lets the machine runtime, device models and call binding, which are the code that runs on Tarwin, be exercised by real guests today on the development hosts, without a second VMM. The listed differences are host limits stated at the call (`unsupported`), never silently emulated. The measured exit round trip is reported by `kvmGateExitRoundTripBenchmark` beside the cost of the same path without a guest entry.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1905, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
