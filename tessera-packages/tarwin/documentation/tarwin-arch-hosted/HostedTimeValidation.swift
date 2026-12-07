import DocKit

/// Conceptual contract of hosted reference-timer validation: tarwin-time's
/// production boot calibration over the hosted machine's ACPI tables, event
/// timer registers and invariant counter.
@DocPage(title: "Hosted time validation", path: "tarwin/arch-hosted/time-validation")
enum HostedTimeValidation {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText(#"""
        Section 17.1 makes clock evidence a chain of custody rather than a number a test chooses. Firmware may report the invariant counter's frequency, but boot code must look for a reference clock in firmware tables and use it to corroborate or measure that report. A hosted port that merely returns the machine counter would be circular: the value being checked would also be the value doing the checking. `TarwinArchHostedTime` therefore keeps the three pieces separate. `HostedACPITables` is physical firmware memory, `HostedPlatformTimerBus` is the boot CPU's counter and register-access path, and the calibration policy remains tarwin-time's production algorithm.
        """#)

        DocText("The reference is discovered, not appointed").docHeading(1).tocID("reference-discovery")

        DocText(#"""
        The hosted machine writes real ACPI bytes. Tarwin-time follows the root pointer through the same checksum validation and table parsing it uses on hardware, finds the event-timer block firmware named and receives its physical address. Nothing in the port hands the algorithm a Swift timer object. The register bus then translates exactly those physical addresses into the machine's mapped device-memory window; an address outside the block, an unaligned access or a missing mapping returns no value. The hosted machine has no legacy I/O-port timer, so the discovery result honestly contains no power-management timer rather than simulating one.
        """#)

        DocText(#"""
        Manual machine time is important to the evidence. The event timer's oscillator is driven by the machine counter, while every register read costs the number of counter ticks the hardware description says it costs. A halted timer does not advance merely because a test looked at it; production calibration must enable it. When the firmware report is correct, successful calibration leaves the block running and reports corroborated evidence. When the report is wrong, or the reference oscillator is skewed beyond the policy, the production algorithm refuses the report instead of averaging the disagreement away.
        """#)

        DocText("Absence and unreachability remain exact").docHeading(1).tocID("absence-unreachability")

        DocText(#"""
        A machine whose tables name no event timer is not a failure by itself. An exact firmware frequency report can stand as reported evidence, while a machine with neither report nor reference has no boot frequency. Likewise, once the register block cannot be reached — because its device mapping was removed or the caller is not executing for a hosted CPU — calibration must not invent reference evidence. It either degrades to the exact report or answers that no frequency exists. These are distinct outcomes because they give the kernel different authority downstream.
        """#)

        DocText(#"""
        The supplemental executable conformance row `hosted.time.reference-calibration` carries this boundary in the hosted registry. It constructs the firmware time topology on a fresh manual-time machine, requires production calibration through the hosted ACPI bytes to corroborate the exact counter report and start the halted event timer, then unmaps the register block and requires a second calibration to degrade to reported-only evidence. The row is supplemental development evidence: it proves the hosted composition is linked and behaves, but it does not replace counter-frequency or timer acceptance on the reference architectures.
        """#)

        DocText("Cost and evidence boundary").docHeading(1).tocID("cost-evidence-boundary")

        DocText(#"""
        Calibration cost is bounded by the caller's policy window and the reference's read cost, never by the machine's later timer population or clock history. The port itself performs table lookup and register access only; it keeps no growing log and scans no prior calibrations. The existing benchmark measures repeated boot calibrations over a fixed policy window so a regression in table walking or register access is visible as host-side development evidence.
        """#)

        DocText(#"""
        What remains outside hosted proof is physical clock behavior: oscillator drift, spread-spectrum modulation, suspend loss of a hardware HPET or a reference timer's interaction with real power states. Hosted validation's narrower contract is still load-bearing. When Tarwin composes boot time on the hosted machine, it is exercising tarwin-time's parser, reference selection, counter comparison and failure propagation over independent firmware and device models rather than a mock that returns the expected frequency.
        """#)
    }
}
