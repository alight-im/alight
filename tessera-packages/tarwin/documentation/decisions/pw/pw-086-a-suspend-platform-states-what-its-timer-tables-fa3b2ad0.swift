import DocKit

/// DocKit conversion of `PW-086` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PW-086 — A suspend platform states what its timer tables owe a sleep…", path: "tarwin/decisions/pw/pw-086-a-suspend-platform-states-what-its-timer-tables-fa3b2ad0")
enum DecisionPW086ASuspendPlatformStatesWhatItsFA3B2AD0 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        A suspend platform states what its timer tables owe a sleep: `SuspendPlatform.timersOwed()` returns the `SystemSleepTimers` fold of tarwin-time, or nil when the clocks cannot be read, and `SystemSleep.admit(_:on:…)` blocks on nil, takes the fold's wake and admission, and reads the platform's Boot clock after the tables answered. A platform with no timer tables has the default, an empty fold. `runSuspendCycles` admits this way.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §17.2 rule 2 makes wake-source timers part of a sleep, and §26.2 gives admission no way to learn of them but a value the caller hands in; every caller would have had to remember the fold, and the cycle runner did not. Reading the clock after the fold means a wake that came due while the tables were read is seen as owed and blocks, instead of being programmed as an alarm already in the past. Unreadable clocks refuse because a sleep whose wake time is unknown may not end.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1870, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
