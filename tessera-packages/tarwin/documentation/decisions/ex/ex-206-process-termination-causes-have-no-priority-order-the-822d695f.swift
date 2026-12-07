import DocKit

/// DocKit conversion of `EX-206` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "EX-206 — Process termination causes have no priority order: the first of last-thread exit…", path: "tarwin/decisions/ex/ex-206-process-termination-causes-have-no-priority-order-the-822d695f")
enum DecisionEX206ProcessTerminationCausesHaveNoPriority822D695F {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Process termination causes have no priority order: the first of last-thread exit, `Process.exit`, manage kill or jetsam to claim the process termination bit owns the one transition, and later causes are superseded. Cleanup publishes in the order handles, memory, `TERMINATED` observers, then job accounting. Freeze holds a completed thread at the user-return gate without rewriting its result; process termination is stronger and produces no user return. Thread-start admits only the created-suspended state; starting a running, stopped or exited thread is `BadState`.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 11.5 lists the termination causes and cleanup effects without ranking simultaneous causes, while section 11.1 defines freeze only as stopping at the next return to user. First-claim termination is the smallest exactly-once rule and avoids making the same process die two different ways; publication after resource release prevents an observer from racing live handles or memory. Treating termination as stronger than freeze follows section 11.5's terminal semantics. `Thread.start` has no contract that destroys the caller for a stale state, so `BadState` is the exact object-state error.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 3019, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
