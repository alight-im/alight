import DocKit

/// DocKit conversion of `TA-021` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "TA-021 — Deferred lifecycle worker access to a task-space process runs inside one object-space…", path: "tarwin/decisions/ta/ta-021-deferred-lifecycle-worker-access-to-a-task-space-eabaf0f6")
enum DecisionTA021DeferredLifecycleWorkerAccessToAEABAF0F6 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Deferred lifecycle worker access to a task-space process runs inside one object-space read epoch around a shared exact-live gate. The gate proves the lifecycle token generation and the process address together after the epoch is entered; standing publication uses the same edge for its task-space standing lookup, and footprint-violation enforcement uses it for job accounting. Synchronous task-space callers that already own the live object keep the non-epoch form.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        TA-019 and TA-020 pinned individual death claimants, but queued lifecycle work still carried a process pointer after leaving the queue pop. A process could exit and its fixed task-space slot could be recycled before a standing drain or footprint retry dereferenced that pointer, making deferred level-state work read or charge the slot's next process. The epoch is narrowed to the constant task-space access rather than held over sleepable memory publication, preserving exact object identity without letting a worker stall object reclamation. Tests: `LifecycleAdmissionTests.testDeferredProcessAccessRunsInsideObjectReadEpoch`, `testDeferredProcessAccessRejectsARetiredGeneration`.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 90, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
