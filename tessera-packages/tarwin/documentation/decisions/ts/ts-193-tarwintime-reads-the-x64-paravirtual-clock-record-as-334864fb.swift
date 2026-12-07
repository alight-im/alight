import DocKit

/// DocKit conversion of `TS-193` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "TS-193 — TarwinTime reads the x64 paravirtual clock record as ParavirtualClock.read plus the…", path: "tarwin/decisions/ts/ts-193-tarwintime-reads-the-x64-paravirtual-clock-record-as-334864fb")
enum DecisionTS193TarwintimeReadsTheX64ParavirtualClock334864FB {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `TarwinTime` reads the x64 paravirtual clock record as `ParavirtualClock.read` plus the pure conversion `paravirtualClockNanoseconds`. A consistent copy requires an even nonzero version that survives both payload barriers, a nonzero multiplier and a shift inside the encoding range; anything else is no-evidence for the caller to retry rather than a manufactured sample. The conversion is the format's exact modular fixed-point arithmetic, including wrapping deltas at the anchor.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin.md section 23.7 requires a Tarwin guest to read the paravirtual clock, but every clock in the package read only architectural counters, so under a hypervisor the kernel scaled a virtual counter by the host-invisible calibration of bare metal. The record is the host's own calibration evidence; reading it with exact sequence semantics is the only correct way to consume it, because a torn or never-published record is not a clock. Consumption belongs in the time package beneath the clock compositions rather than in the hypervisor package above them. Tests: `ParavirtualClockTests` exact readback, unpublished/mid-update refusal, corrupted-scale refusal, concurrent-writer consistency, exact-frequency and rational-quantization conversion agreement, anchor wrapping.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 33, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
