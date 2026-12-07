import DocKit

/// DocKit conversion of `PW-088` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PW-088 — The Boot instant of the wake plan is converted to a counter value by the published…", path: "tarwin/decisions/pw/pw-088-the-boot-instant-of-the-wake-plan-is-478eaab3")
enum DecisionPW088TheBootInstantOfTheWake478EAAB3 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The Boot instant of the wake plan is converted to a counter value by the published clocks when the boot CPU parks, not at admission, and the clocks are suspended only around that CPU's idle: devices, the other CPUs and memory go down and come back with `Monotonic` running. When the timekeeper refuses the sleep (no `Power` resource) or the alarm cannot be converted, the CPU does not idle and the rest of the cycle unwinds as for an immediate wake; `lastPark` says which. The tables are told the slept time (`systemSlept`) before any other CPU runs.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Clock corrections between admission and park would make an early conversion wrong. §17.1's "not advancing during system sleep" is about the time nothing runs; device suspend is work that timeouts on `Monotonic` must still bound. Idling without a convertible alarm could sleep past a wake the tables owe, and unwinding through the normal resume keeps one path instead of an error path that leaves devices suspended.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1872, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
