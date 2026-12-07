import DocKit

/// DocKit conversion of `TS-132` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "TS-132 — On a machine with ACPI the second reference of section 17.1 is found and read by the…", path: "tarwin/decisions/ts/ts-132-on-a-machine-with-acpi-the-second-reference-24f773a8")
enum DecisionTS132OnAMachineWithAcpiThe24F773A8 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        On a machine with ACPI the second reference of section 17.1 is found and read by the kernel profile itself (`tarwin-time/Sources/TarwinTime/PlatformReferenceTimers.swift`). `findAcpiReferenceTimers(rootPointer:memory:)` reads the root pointer, the XSDT (revision 2 and later, else the RSDT) and only the signatures of the tables it lists, then the first `FACP` and the first `HPET`; the root pointer and root table must checksum and are refused past 1024 entries, while a damaged `FACP` or `HPET` leaves only that timer absent. The power-management timer is `X_PM_TMR_BLK` where it is stated (system memory or a port), else `PM_TMR_BLK`; it is absent on hardware-reduced ACPI or where `PM_TMR_LEN` is not 4, and `TMR_VAL_EXT` gives its width. The event timer must be in system memory. `EventTimerBlock` reads the main counter with 32-bit accesses only (high, low, high for a 64-bit counter) and sets `ENABLE_CNF` when firmware left the counter halted, writing nothing else. `calibrateCounter(report:timers:policy:bus:)` (and the form taking the boot information block's root pointer) prefers the event timer, then the power-management timer, and with neither calibrates with no reference; a reference that contradicts the report is final and the other timer is not asked. `PlatformTimerBus` has no wait, only the spin hint `relax()`: a wait is counted on the reference itself, ended early by a reference that stands still for 2^16 polls. `CalibrationPolicy.maximumNS` (default 1 s; `windows` now defaults to 6) refines TS-131: a comparison whose reads were too slow to show the tolerance, while still allowing the report, is followed by one four times as long, up to that bound; a comparison the reference contradicts is not stretched.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 17.1 requires calibration "where available" against a second reference, and on x64 the available ones are named only by firmware tables; with TS-131 each port still had to find and read them. Reading only the two tables needed keeps the cost independent of what else firmware publishes. A damaged timer table must not cost the machine its other timer, but a root that cannot be trusted must not be taken for a machine without a reference. 32-bit accesses are the only ones every event-timer implementation accepts. Before the calibration there is no clock to wait by, so a bus-provided wait could not be implemented by a port whose counter states no frequency. Measured under QEMU/KVM here, one event-timer read cost about 60 µs and a port read about 20 µs, which a 50 ms comparison cannot tell from 500 ppm; stretching only inconclusive comparisons keeps a wrong report refused in the time of the shortest ones. A second opinion after a contradiction would let a wrong report through on whichever timer happens to agree.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2469, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
