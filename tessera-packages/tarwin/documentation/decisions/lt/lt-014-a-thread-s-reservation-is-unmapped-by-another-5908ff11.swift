import DocKit

/// DocKit conversion of `LT-014` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "LT-014 — A thread's reservation is unmapped by another thread, never by itself…", path: "tarwin/decisions/lt/lt-014-a-thread-s-reservation-is-unmapped-by-another-5908ff11")
enum DecisionLT014AThreadSReservationIsUnmapped5908FF11 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        A thread's reservation is unmapped by another thread, never by itself: `threadExit(code:runtime:)` pushes the thread's record on a lock-free list and exits; the next spawn, or `reclaimExitedThreads`, polls each listed thread with `Object.wait` for `terminated` and unmaps only those the kernel reports gone, putting the others back. A detached thread is watched through its own handle, a joinable one through a Wait-only duplicate LibTessera keeps, so the caller closing its handle cannot strand the stack.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        A thread cannot unmap the stack it is running on, and unmapping before the kernel has stopped the thread would let it run on freed memory. The cost of a reclaim pass follows the number of exited threads, not of live ones.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2186, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
