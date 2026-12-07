import DocKit

/// DocKit conversion of `KC-029` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "KC-029 — Supersedes the wake-chain half of KC-014. kcore KernelMutex keeps bit 31 set in a free…", path: "tarwin/decisions/kc/kc-029-supersedes-the-wake-chain-half-of-kc-014-8f98eeec")
enum DecisionKC029SupersedesTheWakeChainHalfOf8F98EEEC {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Supersedes the wake-chain half of KC-014. kcore `KernelMutex` keeps bit 31 set in a free ownership word while that bit represents demand, and carries an exact fixed-storage count of threads between committing to the backend queue and returning from it. An acquisition that sees the bit clears it only when the count is zero; otherwise the bit survives ownership. Unlock leaves the bit in the free word and wakes one waiter, so the wake is chained through later ownership transfers rather than depending on the first woken thread losing its acquisition race.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 15.2 fixes the owner-word plus waiters-flag shape but not how one bit represents the number of waiters. KC-014 cleared the bit on every unlock and relied on woken waiters to publish it again; when the one woken waiter won ownership, every waiter still asleep became invisible to the next unlock. The exact count preserves fixed storage and no implicit allocation, and it is consulted only once the demand bit is set, so an uncontended acquire still reads only the ownership word. `kernelMutexWakeChainReachesEveryQueuedWaiter` runs two real hosted waiters through a wait-on-address backend whose queueing comparison is atomic and proves that both acquire without a timeout rescue.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2932, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
