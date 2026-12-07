import DocKit

/// DocKit conversion of `OB-054` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "OB-054 — A statistical profiling extension samples beside the session's counter, never in place of it.", path: "tarwin/decisions/ob/ob-054-a-statistical-profiling-extension-samples-beside-the-4d0bd092")
enum DecisionOB054AStatisticalProfilingExtensionSamplesBeside4D0BD092 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        A statistical profiling extension samples beside the session's counter, never in place of it. `CounterHardware` gains `detachSampling`, `endSampling`, `sampled` and `takeSample` (defaults: no extension). When a session with a period is scheduled onto a counter, `CpuCounters` offers its sampling to the unit's extension with the events left of the current period; if the extension takes it, the counter runs as a counting counter and `CpuCounters.overflow` delivers one `PreciseSample` (source, sampled instruction, kernel or user, data address, latency) per record the extension wrote, as `(token, PreciseSample?)`; nil marks a sample the counter's own interrupt took. An extension samples for one session per CPU at a time; a session whose event it cannot sample, and a second sampling session, are sampled by counter overflow.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 28.3: the extensions "are used where present", and a session's total must stay exact. PEBS reloads its counter from the debug store and loses the events between the wrap and the record, SPE and IBS count with an interval counter of their own; a separate counter for the total keeps `read` exact on all three and makes them one mechanism. Each extension has one buffer or one set of sample registers per CPU, so it cannot tell two sessions' samples apart.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 444, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
