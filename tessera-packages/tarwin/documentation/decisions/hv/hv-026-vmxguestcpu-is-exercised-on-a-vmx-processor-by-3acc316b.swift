import DocKit

/// DocKit conversion of `HV-026` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "HV-026 — VMXGuestCpu is exercised on a VMX processor by the VMX machine monitor…", path: "tarwin/decisions/hv/hv-026-vmxguestcpu-is-exercised-on-a-vmx-processor-by-3acc316b")
enum DecisionHV026VmxguestcpuIsExercisedOnAVmx3ACC316B {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `VMXGuestCpu` is exercised on a VMX processor by the VMX machine monitor (`tarwin-hv/tests/VMXMachine`): a bare-metal image, built by `build.sh` from the package's sources with Embedded Swift, that is the whole kernel of one QEMU/KVM machine with nested VMX. It is a test composition with one processor and one machine of up to 16 vCPUs, which it runs in turn for a quarter of a millisecond each. It runs unchanged the stage-two tables (`GuestRadixTables`, EPT), the run admission of HV-023, the run path and the local APICs; it has no object layer, so handles are small integers and a memory object is a range of the machine's RAM that the VMM names. The §23.3 calls reach it through a mailbox in that RAM, a file the VMM maps too: 64 slots, each holding the call number, the six argument words of HV-015, the status and first result word, and the register or exit-record words that on Tarwin are read from and written to the caller's memory. A slot is posted by the VMM and marked done by the monitor, so concurrent calls from several VMM threads, a blocked `run` among them, each have their own. The exit record's word encoding moved to `ExitWire.swift` in `TarwinHV` so the monitor and the call provider share one encoder. The monitor takes the time-stamp counter's rate from the KVM clock page when the machine offers one and measures it against the interval timer otherwise. An event whose delivery any VM exit interrupted, not only a stage-two fault, is injected again on the next entry; a stage-two leaf may now carry all three rights.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        A run path that only replays exits proves its logic, not its agreement with a processor: entry checks, the unrestricted guest's real-mode start, EPT faults during event delivery and the preemption timer only show on VMX. Both defects named here were found by booting Linux on it. KVM's nested VMX is the one VMX processor every x86-64 Linux build host can offer, and a mailbox in shared RAM carries the call words without the monitor needing a device model or the VMM a driver. Keeping the monitor a test composition keeps the kernel's own composition (VM objects, scheduler contexts) the only production one.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1576, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
