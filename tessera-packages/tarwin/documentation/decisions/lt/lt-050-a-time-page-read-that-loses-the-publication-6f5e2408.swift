import DocKit

/// DocKit conversion of `LT-050` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "LT-050 — A time-page read that loses the publication race is retried with a bounded exponential…", path: "tarwin/decisions/lt/lt-050-a-time-page-read-that-loses-the-publication-6f5e2408")
enum DecisionLT050ATimePageReadThatLoses6F5E2408 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        A time-page read that loses the publication race is retried with a bounded exponential backoff before it is unavailable: LibTessera watches only the train-shared page's atomic sequence word to tell a writer in progress from a suspended or invalid clock, delays by repeated counter reads (never a trap), and still gives up after a fixed bound. A consistently unavailable page does not pay the backoff.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin sections 10.4 and 17.1 make clock reads syscall-free but do not say how user space behaves when it overlaps the writer's ordered-field update. A tight retry loop can finish all of the underlying reader's attempts inside one publication on a busy or continuously slewing system, manufacturing `BadState` where waiting a few counter reads would return the time. The bound preserves the no-indefinite-spin rule; repeated counter reads work with hardware and simulated counters and do not require the counter to advance while the reader waits.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2222, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
