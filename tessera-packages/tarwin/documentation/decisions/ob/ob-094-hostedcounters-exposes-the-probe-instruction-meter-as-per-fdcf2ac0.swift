import DocKit

/// DocKit conversion of `OB-094` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "OB-094 — HostedCounters exposes the probe instruction meter as per-CPU composition operations…", path: "tarwin/decisions/ob/ob-094-hostedcounters-exposes-the-probe-instruction-meter-as-per-fdcf2ac0")
enum DecisionOB094HostedcountersExposesTheProbeInstructionMeterFDCF2AC0 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `HostedCounters` exposes the probe instruction meter as per-CPU composition operations: `armInstructionMeter`, `hasInstructionMeter` and `readInstructionMeter` run through the same current-CPU, interrupt-masked counter ownership path as session operations. Arming remains an explicit boot action of the composing kernel; a false answer means that CPU's unit could not reserve the counter and probes must not be attached.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        OB-093 made the meter a counter of each CPU's unit but left the hosted composition without a way to claim or read it. Routing meter access through `HostedCounters`' existing ownership discipline preserves the invariant that only the executing CPU mutates its widening state and keeps the operation available to the hosted kernel without giving the probe machinery a second, divergent counter path.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2898, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
