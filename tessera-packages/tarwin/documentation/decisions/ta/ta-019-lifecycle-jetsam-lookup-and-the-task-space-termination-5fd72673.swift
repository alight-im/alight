import DocKit

/// DocKit conversion of `TA-019` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "TA-019 — Lifecycle jetsam lookup and the task-space termination attempt run inside one object-space read epoch.", path: "tarwin/decisions/ta/ta-019-lifecycle-jetsam-lookup-and-the-task-space-termination-5fd72673")
enum DecisionTA019LifecycleJetsamLookupAndTheTask5FD72673 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Lifecycle jetsam lookup and the task-space termination attempt run inside one object-space read epoch. The lifecycle gate first proves the exact koid generation live; the epoch then keeps the fixed process slot from being recycled beneath the attribution edge if the process exits and finishes cleanup concurrently.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        A generation proof alone ended when the lifecycle gate was released: a concurrent exit could finish cleanup, release the kernel reference and recycle the pinned process slot before `terminate` ran, letting an out-of-memory claimant hit a new process. Taking an object reference is not the correct owned fix because process destruction and slot retirement belong to the call layer; the public read epoch is exactly the reuse barrier Tarwin already defines for that storage. If the process exits first, `terminate` loses the first-claimant race on the still-unrecycled slot rather than killing a later occupant. Test: `LifecycleAdmissionTests.testMemoryTerminationRunsInsideTheObjectReadEpoch`.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 111, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
