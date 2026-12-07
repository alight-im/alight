import DocKit

/// DocKit conversion of `MM-227` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "MM-227 — KernelMutex's owner word is the one record of mutex ownership.", path: "tarwin/decisions/mm/mm-227-kernelmutex-s-owner-word-is-the-one-record-f350ce7c")
enum DecisionMM227KernelmutexSOwnerWordIsTheF350CE7C {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `KernelMutex`'s owner word is the one record of mutex ownership. `KernelMemorySpace.serialized` asks `isHeldByCurrentThread` instead of keeping a parallel owner-and-depth cache. When acquisition finds the owner bits free, it preserves the waiters bit in the new word, so a waiter that wins while another waiter is still queued cannot erase demand and make a later unlock wake nobody.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        The intermittent hosted failure showed the lock word naming the caller while the parallel owner cache did not; whatever ordering or corruption produced that divergence, two ownership records can always disagree, while the mutex word is authoritative. Re-entry through that word is exactly the memory-lock recursion MM-221 allows. Preserving demand is the fixed-storage alternative to counting waiters: it can produce a wake with no waiter left, but it cannot strand one. `kernelMutexAcquisitionKeepsWaiterDemandVisibleToUnlock` covers the wake behavior and `MemorySpaceTests` covers holder re-entry and four-thread serialization.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2700, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
