import DocKit

/// DocKit conversion of `TS-106` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "TS-106 — The x64 deadline-timer probe (tarwin-time/tests/X64DeadlineProbe) takes the TSC rate…", path: "tarwin/decisions/ts/ts-106-the-x64-deadline-timer-probe-tarwin-time-tests-2f650523")
enum DecisionTS106TheX64DeadlineTimerProbeTarwin2F650523 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The x64 deadline-timer probe (`tarwin-time/tests/X64DeadlineProbe`) takes the TSC rate only from what the machine reports (CPUID leaf 15H's crystal ratio, else the hypervisor timing leaf 4000_0010H) and corroborates it against the chipset power-management timer over at least 50 ms, before the first deadline and again after the last; it never derives a rate from the measurement. A CPU without x2APIC or TSC-deadline, without an invariant TSC, without a reported rate, or with a rate the reference contradicts is refused before `IA32_TSC_DEADLINE` or the LVT is written. A second image, built with `CORROBORATED_TSC`, omits only the invariant-TSC CPUID check; the script uses it solely when KVM cannot offer the bit, after showing that the strict image refuses on that machine, and reports which image passed.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 5.1 makes x2APIC and an invariant TSC with TSC-deadline mode mandatory, and section 17.1 requires calibration against the firmware-reported frequency and a second reference. QEMU's emulated CPUs have no TSC-deadline timer, so the path can only run under KVM, and a build host that is itself a virtual machine may hide the invariant-TSC bit. The probe is one CPU that never enters a sleep state, so within it a rate that the second reference confirms before and after is what the deadlines rely on; the kernel's own admission stays strict.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1616, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
