import DocKit

/// DocKit conversion of `PW-022` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PW-022 — SystemSleep retains the exact folded TimerWakePlan with an admitted cycle token and…", path: "tarwin/decisions/pw/pw-022-systemsleep-retains-the-exact-folded-timerwakeplan-with-an-e9cff7c8")
enum DecisionPW022SystemsleepRetainsTheExactFoldedTimerwakeplanE9CFF7C8 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        SystemSleep retains the exact folded `TimerWakePlan` with an admitted cycle token and passes that immutable value to the platform parking primitive. The platform treats a `.atBoot` instant already reached by park time as an immediate wake; `.unavailable` and due instants are never admitted. No suspend entry point accepts or recomputes a separate low-power wake program.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin §26.2 requires wake timers to wake the machine from sleep. Even with serialized inputs, recomputing the nearest wake at park time—or accepting a second value from the caller—creates an avoidable admission/programming split in which a cycle can be validated against one deadline and armed for another. Carrying the admission value through the token boundary makes the required equality structural while preserving the running system's ability to handle timer interrupts that fire before deep idle.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1806, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
