import DocKit

/// DocKit conversion of `PW-107` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PW-107 — In the Power suite's cycle runner, a cycle whose own self-wake came due before…", path: "tarwin/decisions/pw/pw-107-in-the-power-suite-s-cycle-runner-a-eb024b69")
enum DecisionPW107InThePowerSuiteSCycleEB024B69 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        In the Power suite's cycle runner, a cycle whose own self-wake came due before admission (the Boot clock read after the refusal is at or past the alarm's deadline) never suspended: the kernel refused to sleep past a due wake, as §26.2 has it. The runner cancels the alarm and plans that cycle again, at most `recoveryAttempts` times, and counts it in `SuspendCycleTally.replanned`; after that the cycle fails as `wakeDueBeforeSleep`. Any other refused admission still fails the cycle at once. The suite needs 10,000 suspend-resume cycles, and a refusal that was correct is neither one of them nor a failed one. On the emulated machines of a busy shared host, where a clock read is an exit to an emulator the host deschedules for milliseconds, a 200 µs interval was missed by 3 to 900 of 10,000 cycles; the guest plan now idles 2 ms per cycle.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin §34.1 Power suite; §26.2
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1891, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
