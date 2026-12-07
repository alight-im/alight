import DocKit

/// DocKit conversion of `TS-126` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "TS-126 — Section 17.1 has the counters \"calibrated at boot against the firmware-reported…", path: "tarwin/decisions/ts/ts-126-section-17-1-has-the-counters-calibrated-at-ded0dbf0")
enum DecisionTS126Section171HasTheCountersDED0DBF0 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Section 17.1 has the counters "calibrated at boot against the firmware-reported frequency and, where available, a second reference" and does not say what the calibration does on each outcome. `HostedMachine.bootCounterFrequency(policy:wait:)` (`tarwin-time/hosted/Sources/TarwinTimeHosted/BootCalibration.swift`) runs it on the hosted machine's time hardware (AH-044): the frequency is the one firmware reports and is never derived from the measurement (as TS-106 has it for the x64 probe); with a second reference the report is accepted only when `BootCounterRate` holds over an interval of at least `HostedCalibrationPolicy.minimumNS` on that reference, within `tolerancePPM` of the time compared plus one count of the reference at each end; with no second reference the report is accepted as it is; with no reported frequency, or a report the reference contradicts, there is no clock and the boot is refused (`HostedTimeFailure`). The default tolerance is 500 ppm. The reference is read at most twice the number of times an honest counter needs, each read less than a quarter of the reference's wrap after the last, and `ReferenceCounter` (`tarwin-time/Sources/TarwinTime/ReferenceCounter.swift`) extends the wrapping count.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        A rate measured against a second reference carries that reference's error and its read latency into every clock; a firmware rate that a reference contradicts means one of the two is wrong and the kernel cannot tell which, so refusing is the only answer that never publishes a wrong clock. 500 ppm is the most the time service may slew UTC (section 17.1): a counter further from real time than that is one the service could not hold to it. "Where available" is the spec's own allowance for the machine with one clock. The bound on reads makes a counter far faster than reported end the comparison as a refusal instead of a wait that never ends.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2463, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
