import DocKit

/// DocKit conversion of `KC-024` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "KC-024 — Remote function calls (section 18.3) go through kcore KernelRemoteCallQueue, one per…", path: "tarwin/decisions/kc/kc-024-remote-function-calls-section-18-3-go-through-c939e7b4")
enum DecisionKC024RemoteFunctionCallsSection183C939E7B4 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Remote function calls (section 18.3) go through kcore `KernelRemoteCallQueue`, one per CPU: a lock-free multi-producer stack of caller-owned, pinned `KernelRemoteCall` requests. `post` claims the request (idle to pending by compare-exchange; a request still posted is refused as `busy`), stores two opaque words (`routine`, `argument`) and pushes it; it reports whether the queue was empty before, and the sender sends the architecture's remote-call IPI exactly then. The target's interrupt handler calls `drain`, which detaches the whole list with one exchange, runs it oldest first through the closure it is given and releases each request to idle after its routine returned; a sender that needs the result waits for `isIdle`. Nothing allocates, locks, sleeps or masks interrupts, so posting is legal in every context, including from a routine being drained.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 18.3 names remote function calls but no mechanism. The request is the sender's so that asking can never fail for lack of memory and costs no allocation on a path used for TLB shootdown and timer migration. The routine is a word the composition interprets, not a stored function value: the kernel profile (KC-021) refuses an `@AnyContext` call through a stored function, and a closed set of routine numbers is what a kernel has. The empty-to-non-empty report gives one IPI per burst and cannot lose a wakeup: a post either lands before the drain's exchange and is run by it, or finds the queue empty and asks for a new interrupt. Per-call cost is measured not to follow queue length (`remoteCallCostPerCallDoesNotFollowQueueLength`), and four concurrent senders of 20,000 calls each lose none when the target drains only on the reported interrupts.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1680, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
