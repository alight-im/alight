import DocKit

/// DocKit conversion of `TS-158` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "TS-158 — Permanent removal from the scheduler is the lazy-unit storage lifetime boundary.", path: "tarwin/decisions/ts/ts-158-permanent-removal-from-the-scheduler-is-the-lazy-536e954f")
enum DecisionTS158PermanentRemovalFromTheSchedulerIs536E954F {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Permanent removal from the scheduler is the lazy-unit storage lifetime boundary. `SchedulerMachine.releaseExtendedVectors(thread:)` is called exactly once after the queue removal, and after the final machine-frame transition when the removed thread was running; export/import migration is not removal and releases nothing. `LazyVectorMachine` forwards the hook to its architecture port, and the aarch64 and x64 ports forward it to the pinned multi-unit store, which returns every unit area of the thread. The hook cannot fail because teardown after removal must not resurrect or retain the thread.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 12.10 rule 3 requires per-thread lazy state and says migration preserves its mask, but does not say when the pinned storage behind it may be recycled. A thread object or handle can outlive the thread's last execution, yet once the scheduler has removed the thread no user instruction, save or restore can ever touch that state again; waiting for object destruction would only pin memory longer. Releasing at migration would violate the mask-preservation rule, so the boundary is permanent scheduler removal rather than either object lifetime or CPU movement. Making the hook a defaulted machine operation keeps machines without lazy units cost-free while letting every accounting and measurement adapter forward it explicitly.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2495, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
