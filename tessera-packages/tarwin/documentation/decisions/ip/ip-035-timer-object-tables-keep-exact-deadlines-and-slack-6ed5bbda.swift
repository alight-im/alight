import DocKit

/// DocKit conversion of `IP-035` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "IP-035 — Timer object tables keep exact deadlines and slack-window ends in two parallel embedded…", path: "tarwin/decisions/ip/ip-035-timer-object-tables-keep-exact-deadlines-and-slack-6ed5bbda")
enum DecisionIP035TimerObjectTablesKeepExactDeadlines6ED5BBDA {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Timer object tables keep exact deadlines and slack-window ends in two parallel embedded binary heaps over the same fixed slots. `nextDeadline` is the earliest closing coalescing window for timer-wheel programming, while `fireDue` still delivers in exact-deadline order; periodic rearming recomputes the next window with saturating arithmetic.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin section 17.2 requires timer coalescing within caller-stated slack, but does not specify how the programming instant is chosen. The earliest closing window is the greedy interval-coalescing choice: it never fires before an exact deadline or after that timer’s slack, and it lets every overlapping timer become visible to one `fireDue` turn. A single heap cannot represent both delivery order and window-end order, while scanning live timers would make clock programming cost grow with unrelated timers.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1412, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
