import DocKit

/// DocKit conversion of `TS-088` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "TS-088 — System-sleep admission for timers is explicit and queue-local: after draining due…", path: "tarwin/decisions/ts/ts-088-system-sleep-admission-for-timers-is-explicit-and-a709cfca")
enum DecisionTS088SystemSleepAdmissionForTimersIsA709CFCA {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        System-sleep admission for timers is explicit and queue-local: after draining due timers, any remaining wake-source timer in a Monotonic queue refuses system sleep; unmarked Monotonic timers and every Boot or UTC timer do not. A refused Monotonic wake source still never programs the independent wake alarm, because its clock stops while asleep. The query is a constant-time wake-heap count read and the power composer ORs queue results before choosing sleep.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 17.2 requires wake-source timers to wake the system while other timers are deferred. For a Monotonic deadline those outcomes cannot both be implemented by an alarm: Monotonic does not advance during sleep, so the alarm would wake at a boot-time instant unrelated to the requested monotonic deadline. TS-009 selected sleep refusal for this case; TS-088 supersedes TS-059 because section 17.2 gives wake-source marks an unqualified system-wake obligation. The queue interface previously exposed only wake programming and could not distinguish refusal from the absence of a wake. Constant-time admission keeps suspend latency independent of the 65,536-timer process bound; Boot and UTC remain admissible because their independent alarm conversion is exact.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1449, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
