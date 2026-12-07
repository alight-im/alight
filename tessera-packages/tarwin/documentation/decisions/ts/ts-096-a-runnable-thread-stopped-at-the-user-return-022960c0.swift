import DocKit

/// DocKit conversion of `TS-096` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "TS-096 — A runnable thread stopped at the user-return boundary by a job freeze is parked: it…", path: "tarwin/decisions/ts/ts-096-a-runnable-thread-stopped-at-the-user-return-022960c0")
enum DecisionTS096ARunnableThreadStoppedAtThe022960C0 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        A runnable thread stopped at the user-return boundary by a job freeze is parked: it stays counted in its class's load and weight but leaves the ordered tree and the ready-age heap until it is resumed.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Dispatch, starvation and migration never step over stopped threads, so a frozen job of thousands of threads costs the CPU nothing per decision. Stop and resume become one tree removal or insertion (about 80 ns each at 64 residents) instead of a flag write.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1607, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
