import DocKit

/// DocKit conversion of `PW-153` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PW-153 — The power-service deadline and thermal-poll deadline are independent Boot-domain…", path: "tarwin/decisions/pw/pw-153-the-power-service-deadline-and-thermal-poll-deadline-abe1fb9b")
enum DecisionPW153ThePowerServiceDeadlineAndThermalABE1FB9B {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The power-service deadline and thermal-poll deadline are independent Boot-domain sources of a deep per-CPU timer lane. `registerKernelPowerDeadlineSource` registers each owner's source, `programKernelPowerDeadline` publishes the exact announced Boot instant and replans the lane comparator in one serialized operation, and `publishKernelPowerDeadline` is the publication-only form used while a split comparator interrupt is being drained. `UInt64.max` is withdrawal; a wrong-domain, dead or reused key is refused before hardware is touched.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Both machine hooks already deliver one coalesced Boot instant, but without a power-owned join every kernel composition would have to rediscover the deep lane's domain rule, sentinel conversion and split-interrupt ordering. Independent registrations preserve owner routing when the comparator root identifies power-service or thermal work, while the shared center ensures the earliest deadline of every subsystem programs the one architectural comparator.
        """#)

        DocText("Rejected alternatives").docHeading(1).tocID("rejected-alternatives-1")

        DocMarkdown(#"""
        Giving power its own timer queue or comparator (rejected: duplicates tickless infrastructure and can order concurrent subsystem deadlines incorrectly). Treating the deadlines as Monotonic (rejected: both machine contracts name Boot instants). Reprogramming in the middle of a comparator interrupt (rejected: multiple owners can produce repeated or stale programs before the final post-drain center state is known).
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 108, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.

        The markdown row has more populated cells than the headed Decision and Reason columns; additional cells are preserved under descriptive headings rather than being compressed away.
        """#)
    }
}
