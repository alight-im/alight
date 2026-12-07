import DocKit

/// DocKit conversion of `PW-033` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PW-033 — The kernel side of WakeLock.acquire decides in this order: wire shape (kind 0–3, reason…", path: "tarwin/decisions/pw/pw-033-the-kernel-side-of-wakelock-acquire-decides-in-ea1a88c4")
enum DecisionPW033TheKernelSideOfWakelockAcquireEA1A88C4 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The kernel side of `WakeLock.acquire` decides in this order: wire shape (kind 0–3, reason at most 64 bytes), authority, the port handle, the reason copy, the completion reservation, the lock, the handle. Authority per kind is: Cpu and Network need `tessera.power.wakelock`; Display needs the caller to be the front-most application and no entitlement; Audio needs the caller to have an active audio output stream and no entitlement. A faulting reason is InvalidArgument only for a caller that passed authority and port checks. The completion is reserved on the port before the lock is created and carries the new handle; a full port, lock table or handle table is `Limit` and leaves no lock, handle or reservation. The acquisition is reported to the audit log before the completion is posted.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        LibTessera §18.2 gives the entitlement and says only "Display needs only front-most; Audio is automatic". Reading user memory after authority tells an unentitled caller nothing about its own address space through this call; reserving the completion first means an acquired lock can never exist without its handle reaching the caller.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1817, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
