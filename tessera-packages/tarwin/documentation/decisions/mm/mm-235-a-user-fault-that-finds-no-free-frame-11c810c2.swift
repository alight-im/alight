import DocKit

/// DocKit conversion of `MM-235` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "MM-235 — A user fault that finds no free frame waits outside the memory lock through…", path: "tarwin/decisions/mm/mm-235-a-user-fault-that-finds-no-free-frame-11c810c2")
enum DecisionMM235AUserFaultThatFindsNo11C810C2 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        A user fault that finds no free frame waits outside the memory lock through `KernelMemorySpace.pageFaultWaitingForMemory`: each attempt completes before the faulting thread queues on the pressure object, `.freed` retries the fault, and reclamation exhaustion or thread interruption resolves the access as a backing-failure exception (or user-copy fixup). The non-waiting fault entry remains available for trap compositions that own their own retry policy.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin sections 13.5 and 14.5 require a faulting thread to wait for reclamation rather than fail merely because no frame is free, but do not define where the sleep sits. The memory space itself serializes resolution under the memory lock, so sleeping inside it would deadlock reclamation; retrying after each completed attempt keeps the lock ordering exact. Exhaustion cannot produce a mapping and interruption must let termination proceed, so both use the access failure the section already defines. `PressureTests.testAPageFaultThatNeedsAFrameWaitsForReclamationAndRetries` proves sleep, reclamation, retry, publication and data preservation.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2906, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
