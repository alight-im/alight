import DocKit

/// DocKit conversion of `TS-017` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "TS-017 — QoS and deadline class transitions rebase a thread's virtual start relative to the destination class clock.", path: "tarwin/decisions/ts/ts-017-qos-and-deadline-class-transitions-rebase-a-thread-a1398189")
enum DecisionTS017QosAndDeadlineClassTransitionsRebaseA1398189 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        QoS and deadline class transitions rebase a thread's virtual start relative to the destination class clock. This supersedes TS-011's absolute-position rule.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Each class has an independent virtual clock; carrying an absolute timestamp across clocks changes the thread's lag and can give it an unfair service windfall.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 659, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
