import DocKit

/// DocKit conversion of `TS-047` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "TS-047 — A successful published clock update invokes timer replanning with the new kernel clock…", path: "tarwin/decisions/ts/ts-047-a-successful-published-clock-update-invokes-timer-8d1abd5d")
enum DecisionTS047ASuccessfulPublishedClockUpdateInvokes8D1ABD5D {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        A successful published clock update invokes timer replanning with the new kernel clock and the same counter sample before the clock lock is dropped. Publication happens first; rejected updates and sequence-exhaustion failure invoke no replanning, and timerless boot callers may use an empty edge.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 17.2 requires deadlines to be programmed on the architectural timer but does not connect privileged clock mutation to recomputing UTC, Boot and Monotonic wake plans. Publishing first prevents an IRQ that arrives during reprogramming from acting on a hybrid old/new clock state, while a mandatory edge for timer owners prevents a UTC step or slew from leaving the comparator at the pre-update deadline.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 873, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
