import DocKit

/// DocKit conversion of `VM-063` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "VM-063 — Section 24.4 lists \"device and CPU hot-plug\" and says nothing of how a guest learns…", path: "tarwin/decisions/vm/vm-063-section-24-4-lists-device-and-cpu-hot-a20cdc81")
enum DecisionVM063Section244ListsDeviceAndA20CDC81 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision and rationale").docHeading(1).tocID("decision-and-rationale")

        DocMarkdown(#"""
        Section 24.4 lists "device and CPU hot-plug" and says nothing of how a guest learns that its machine gained a processor; section 23.4 leaves everything but the local APIC, timers and pvclock to the VMM. On the KVM-hosted x64 machine a machine is made for `maximumCpus` processors and starts with `cpus` of them (`HostMachineConfiguration.maximumCpus`, `tvmm run --max-vcpus <n>`); `HostMachineControl.addCpu()` (each SIGUSR1 to `tvmm run`) adds the next one while it runs. The machine stays ACPI hardware-reduced. tvmm emulates an I/O APIC (`tvmm/Sources/TVMM/X64Events.swift`: 24 lines at 0xFEC0_0000, identifier 254, each edge sent as the interrupt message its redirection entry describes through the hypervisor's message injection, an edge on a masked or refused line kept until the line changes) whose one user is an ACPI generic event device (`ACPI0013`, line 16). The MADT names the I/O APIC and gives every processor the machine can have an entry: the boot ones enabled, the others online capable. The DSDT has a processor device (`ACPI0007`) for each, whose `_STA` reads the processor's bit in the present words of the event registers (0xFEC0_1000: a status word, present words, arrival words) and whose `_MAT` is the processor's enabled local APIC structure (Linux takes a hot-added processor's APIC identifier from there, not from the MADT). Adding a processor makes its vCPU, held by the hypervisor in wait-for-startup like every x64 secondary, sets its present and arrival bits and the status bit, and raises the event line; the guest's `_EVT` acknowledges the status, takes the arrival bits and notifies each processor's device (device check), and the guest starts the processor with INIT and a startup message when it brings it online. The status is acknowledged before the arrivals are read, so a processor added while the method runs is found by this run or by the interrupt it raised. On KVM a vCPU made after the guest set its APIC modes is not in the table KVM routes interprocessor messages by until a local APIC's state is written, so the gate writes the new vCPU's local APIC state back when it makes one (`KvmCallGate.publish`). Processors are added in index order and are not removed: removal needs the guest's cooperation (`_EJ0`) and is not part of this decision. The event state is device 33 of a snapshot; a snapshot's shape has the processors present when it was taken, and it is restored into a machine started with that many `cpus` and the same `maximumCpus`, after which more can be added. The vCPU kick signal of the KVM gate is a real-time signal, leaving SIGUSR1 (add a processor) and SIGUSR2 (take a snapshot) to the operator. Limits: at most 254 processors on a machine with events (local APIC identifiers below the I/O APIC's).
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1928, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.

        The markdown row has one populated cell after its identifier, so the conversion does not invent a boundary between decision and reason.
        """#)
    }
}
