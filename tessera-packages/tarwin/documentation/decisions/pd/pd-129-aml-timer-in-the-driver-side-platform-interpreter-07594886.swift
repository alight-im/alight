import DocKit

/// DocKit conversion of `PD-129` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PD-129 — AML Timer in the driver-side platform interpreter is the machine host's monotonic 100…", path: "tarwin/decisions/pd/pd-129-aml-timer-in-the-driver-side-platform-interpreter-07594886")
enum DecisionPD129AmlTimerInTheDriverSide07594886 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        AML `Timer` in the driver-side platform interpreter is the machine host's monotonic 100 ns clock through `AMLHost.timer()`. A host without a trustworthy clock refuses the operator; the interpreter never substitutes its evaluation step count or any other progress measure. `BusRegionHost` forwards the clock unchanged because GPIO and I2C attachment does not own platform time.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        ACPI 6.4 defines `Timer` as monotonic time, while Tarwin.md section 19.1 requires firmware enumeration not to invent evidence. Returning the interpreter step count made time depend on how much AML had run and could satisfy firmware timeout loops without time passing. Failing closed leaves the machine composition responsible for supplying its real monotonic clock, the same boundary the kernel's `AcpiHost.timer()` already exposes. Test `InterpreterTests.testTimerReadsTheMachinesMonotonicClock`.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2834, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
