import DocKit

/// DocKit conversion of `VM-043` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "VM-043 — tvmm's Linux-host stack is generic over the gate that answers the §23.3 calls…", path: "tarwin/decisions/vm/vm-043-tvmm-s-linux-host-stack-is-generic-over-d99fddb4")
enum DecisionVM043TvmmSLinuxHostStackIsD99FDDB4 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        tvmm's Linux-host stack is generic over the gate that answers the §23.3 calls: `TvmmHostGate` (`tvmm/Sources/TVMMLinux/VmxMonitorGate.swift`) adds to `TvmmCallGate` what a host must supply besides the calls, creating a memory object, reaching its bytes and closing a handle, and `LinuxGuest.run(_:gate:)` runs the VM-041 machine on any such gate. `KvmCallGate` is one; `VmxMonitorGate` is the other, which starts the VMX machine monitor of HV-026 under QEMU with the machine's RAM in an unlinked shared-memory file and carries each call through the monitor's mailbox, waiting for the answer by looking, then yielding, then sleeping in short steps. The emulator runs under a shell that kills it when a pipe from tvmm closes, so the machine ends with the gate and also when the tvmm process dies. A monitor holds one machine, so each guest has its own gate.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        The device models, machine runtime and boot code must not differ between hypervisors, or a boot on one proves nothing about the other; a gate protocol makes the hypervisor the only variable. Polling shared memory is the only wake-up a bare-metal image without devices can give a host process, and it exists only in this test path: on Tarwin the same words travel by system call. A machine that outlived its VMM would spin a host processor forever. Proven by booting Linux with one and four processors on `VMXGuestCpu` (`linuxGuestBootsOnTheVmxRunPath`).
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1908, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
