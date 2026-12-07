import DocKit

/// DocKit conversion of `TS-131` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "TS-131 — Section 17.1's boot calibration is one procedure of the kernel profile…", path: "tarwin/decisions/ts/ts-131-section-17-1-s-boot-calibration-is-one-65540835")
enum DecisionTS131Section171SBootCalibration65540835 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Section 17.1's boot calibration is one procedure of the kernel profile, `calibrateCounter(report:reference:policy:hardware:)` (`tarwin-time/Sources/TarwinTime/BootCalibration.swift`), which a port runs over its own `CalibrationHardware` (read the counter, read the second reference, wait); the hosted machine's calibration of TS-126 is now a call of it. It refines TS-126 on the one outcome TS-126 refused outright: a counter whose frequency nothing states exactly (`CounterFrequencyReport.none`, or `.nominal`, a marketing frequency such as CPUID leaf 16H) is measured against the second reference instead of being no clock. A measurement is accepted only from two comparisons, each over at least `CalibrationPolicy.minimumNS` of the reference and each bracketing the frequency more narrowly than `tolerancePPM` (the bracket counts one reference count at each end and the counter reads before and after each reference read), whose brackets intersect; the frequency is the midpoint of the intersection and `CalibratedCounter.Evidence.measured` carries half its width. A measurement further than `nominalTolerancePPM` (default 5%) from a nominal report is refused. An exact report is still never corrected by measurement: it is corroborated or refused as in TS-126, or accepted as reported where there is no reference. Without both an exact report and a reference there is no clock. At most `windows` (default 4) comparisons are made, each bounded in reads as in TS-126. `x64CounterFrequencyReport` says which CPUID leaves are exact (15H with all three fields, the hypervisor timing leaf) and which nominal (16H); `ReferenceTimerDescription` describes the ACPI power-management timer and the HPET from what firmware and the timer state.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 5.1 admits x64 processors with SVM, and those state no counter frequency in CPUID leaf 15H; refusing them would leave a supported machine without a clock, and trusting leaf 16H would publish a clock off by the difference between the marketing and the real frequency. A single comparison can be stretched by an interrupt or a hypervisor pause between the reads of the two timers; the bracket of such a comparison is wide and is discarded, and two independent narrow brackets that disagree show that one of them was disturbed in a way the reads did not reveal. The measured frequency carries the reference's own error, which the time service's slew (500 ppm, section 17.1) can absorb only if the measurement itself adds less than the tolerance. Keeping the exact report authoritative keeps TS-126's reasoning where a report exists.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2468, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
