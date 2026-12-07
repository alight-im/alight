import DocKit

/// DocKit conversion of `PW-028` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PW-028 — Each system power state change is one kernel trace record of kind power: subject zero…", path: "tarwin/decisions/pw/pw-028-each-system-power-state-change-is-one-kernel-6353266a")
enum DecisionPW028EachSystemPowerStateChangeIs6353266A {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Each system power state change is one kernel trace record of kind `power`: subject zero names the system, and the value carries the previous state, the new state, the cause and the standby phase, one byte each from the least significant byte, with the upper four bytes zero. The state machine also keeps saturating Boot-time residency per state and phase, and counts of sleep entries, wakes, maintenance wakes, refusals and spurious returns.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin §28.2 requires power state changes in the trace rings but does not define their payload, and §26.1 requires low drain in suspend without saying how it is observed. A fixed one-word encoding fits the existing 32-byte kernel trace record; residency and counts are what the power service needs to report standby drain and are settled in constant time at each change.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1812, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
