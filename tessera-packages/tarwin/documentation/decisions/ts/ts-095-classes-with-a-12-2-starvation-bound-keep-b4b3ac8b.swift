import DocKit

/// DocKit conversion of `TS-095` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "TS-095 — Classes with a §12.2 starvation bound keep a binary heap of their runnable threads…", path: "tarwin/decisions/ts/ts-095-classes-with-a-12-2-starvation-bound-keep-b4b3ac8b")
enum DecisionTS095ClassesWithA122StarvationB4B3AC8B {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Classes with a §12.2 starvation bound keep a binary heap of their runnable threads ordered by (ready time, virtual deadline, thread id). The starvation grant and the timer that enforces the bound read the root. Among threads of one class that became ready at the same instant the grant goes to the earliest virtual deadline, then the lowest thread id; across classes the higher class still wins.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        The longest waiter is found without visiting the class. The tie previously followed in-class dispatch order, which depends on eligibility at the instant of the grant; a starvation grant exists precisely for threads dispatch order has passed over, so the stable key is the fairer and cheaper tie-break.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1606, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
