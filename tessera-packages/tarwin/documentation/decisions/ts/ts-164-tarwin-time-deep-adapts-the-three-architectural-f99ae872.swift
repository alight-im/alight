import DocKit

/// DocKit conversion of `TS-164` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "TS-164 — tarwin-time/deep adapts the three architectural comparators through one DeepCompareTimerHardware contract.", path: "tarwin/decisions/ts/ts-164-tarwin-time-deep-adapts-the-three-architectural-f99ae872")
enum DecisionTS164TarwinTimeDeepAdaptsTheThreeF99AE872 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `tarwin-time/deep` adapts the three architectural comparators through one `DeepCompareTimerHardware` contract. Compare validation is architecture-exact and shared: aarch64 signed-wraparound accepts only targets at most Int64.max ticks ahead and clamps a just-passed target to the fresh count, x64 refuses only the zero disarm word, and Sstc accepts the whole UInt64 word. Validation reads the architectural counter before touching the old compare; refusal therefore preserves the previously armed state that `DeepTicklessCPU` still believes exists. Once validation succeeds the old compare is disarmed and the new word written in the same masked lane. The embedded adapters use the existing veneer symbols (`tarwin_clock_*`, `tarwin_x64_tsc_*`, `tarwin_rv_*`); the rv64 object is constructible only when firmware's hart frequency equals the calibrated clock frequency.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 17.2 rule 3 names the generic timer, TSC-deadline and Sstc but not their edge encodings or how refusal interacts with tickless state. The lower `tarwin-time` leaves correctly disarm before their own standalone programming operation, but the deep state machine explicitly carries the old program across a refusal; validating first is the ordering that makes that contract true without changing architecture behavior after a valid program. Binding the rv64 frequency at construction prevents compare words computed for one rate from reaching a hart of another. Tests: `DeepArchitectureTimerTests`; benchmark: `testCompareValidationBenchmark`.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 3003, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
