import DocKit

/// DocKit conversion of `OB-093` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "OB-093 — The probe instruction meter of section 27.2 rule 2 is one performance counter of each…", path: "tarwin/decisions/ob/ob-093-the-probe-instruction-meter-of-section-27-2-3336b46b")
enum DecisionOB093TheProbeInstructionMeterOfSection3336B46B {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The probe instruction meter of section 27.2 rule 2 is one performance counter of each CPU's own unit, claimed at boot by `CpuCounters.armInstructionMeter` and never released: it counts retired kernel-mode instructions free-running, without an overflow interrupt, and sessions pass it over at every claim because the slot's bit is folded into the busy mask of `scheduleIn` while never entering `busy` itself. `readInstructionMeter` widens the counter to 64 bits by accumulating the wrapping difference of consecutive readings on the same CPU; the widening is exact for the only comparison ever made, the two readings of one hit, because a hit's bound of 1,000,000 instructions is far inside half the width of even a 32-bit counter, and readings on one CPU are strictly sequential even when a hit interrupts one. The meter counts kernel mode only, since no user code runs inside a hit; a CPU whose unit has no spare counter or no instructions event arms no meter, reads zero, and a composition must then not attach probes at all, because a hit would measure nothing.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 27.2 rule 2 requires a verified worst-case instruction count with the run-time meter as its enforcement (PR-037), but the specification does not say where the meter comes from, and no architecture package reads a retired-instruction counter for the observation platform. Reserving one counter of the session unit is the only arrangement that needs no coordination protocol between the meter and the session scheduler, at the cost of one counter per CPU. Kernel-only counting is the conservative exact measurement of a hit: everything the CPU retires while the probe, its helpers and any interrupting handler run is kernel execution. Software widening is needed because aarch64 event counters are 32 bits before PMUv3p5; the missed-wrap case between hits corrupts only the absolute total, never a within-hit difference, and the hit check `after < before` stays monotonic because the total never decreases.
        """#)

        DocText("Stray duplicate suffix in the markdown source").docHeading(1).tocID("stray-duplicate-suffix")

        DocText(#"""
        The markdown table contains the following unheaded line after the embedded PD-133 row. It is an exact suffix of this OB-093 row rather than a distinct decision; it is retained verbatim here so the conversion drops no source text.

        t, because a hit's bound of 1,000,000 instructions is far inside half the width of even a 32-bit counter, and readings on one CPU are strictly sequential even when a hit interrupts one. The meter counts kernel mode only, since no user code runs inside a hit; a CPU whose unit has no spare counter or no instructions event arms no meter, reads zero, and a composition must then not attach probes at all, because a hit would measure nothing. | Section 27.2 rule 2 requires a verified worst-case instruction count with the run-time meter as its enforcement (PR-037), but the specification does not say where the meter comes from, and no architecture package reads a retired-instruction counter for the observation platform. Reserving one counter of the session unit is the only arrangement that needs no coordination protocol between the meter and the session scheduler, at the cost of one counter per CPU. Kernel-only counting is the conservative exact measurement of a hit: everything the CPU retires while the probe, its helpers and any interrupting handler run is kernel execution. Software widening is needed because aarch64 event counters are 32 bits before PMUv3p5; the missed-wrap case between hits corrupts only the absolute total, never a within-hit difference, and the hit check `after < before` stays monotonic because the total never decreases. |
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 3077, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
