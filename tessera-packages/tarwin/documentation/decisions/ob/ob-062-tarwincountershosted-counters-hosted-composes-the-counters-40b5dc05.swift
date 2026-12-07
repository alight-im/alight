import DocKit

/// DocKit conversion of `OB-062` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "OB-062 — TarwinCountersHosted (counters/hosted) composes the counters over the hosted machine…", path: "tarwin/decisions/ob/ob-062-tarwincountershosted-counters-hosted-composes-the-counters-40b5dc05")
enum DecisionOB062TarwincountershostedCountersHostedComposesTheCounters40B5DC05 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `TarwinCountersHosted` (`counters/hosted`) composes the counters over the hosted machine: `HostedCounterUnit` is the hosted port's performance monitoring unit as `CounterHardware`, and `HostedCounters` holds the session table and one `CpuCounters` per CPU. Every entry runs on the calling CPU with ordinary interrupts masked; the profiling interrupt is non-maskable, but a hosted CPU takes interrupts only at its delivery points and the counter set's methods contain none, so the interrupt never finds the set held; a sample sink that calls back into the counters is refused. A raw selection names a `HostedPerformanceEvent` number. The extension samples only when its description's source is one of the sample record's backends; any other is left to the counter's interrupt. A stop that finds other CPUs still counting sends them a waited remote call to their tick with the caller's set not held. `CpuCounters.scheduleIn` passes over a counter the unit offers and the session cannot use (narrower than 64 bits, or any sampling, on a unit without an overflow interrupt) and asks the unit again with that counter excluded.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 28.3's counters need a machine to run on in hosted tests, with registers that wrap, interrupt and sample by themselves instead of a model the test advances. Holding the set across the remote call would deadlock two CPUs stopping sessions at once. A unit with counters of different widths offered its first free counter, so on one without an overflow interrupt a counting session was refused while a 64-bit counter stood free.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 452, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
