import DocKit

/// DocKit conversion of `TL-007` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "TL-007 — LifecycleCalls composes the complete process, job and thread syscall providers of…", path: "tarwin/decisions/tl/tl-007-lifecyclecalls-composes-the-complete-process-job-and-89062801")
enum DecisionTL007LifecyclecallsComposesTheCompleteProcessJob89062801 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `LifecycleCalls` composes the complete process, job and thread syscall providers of Tarwin section 11 behind one allocation-free `CallProvider`, with exact single-owner routing by call number and separate task/object context inputs because `Thread.id` resolves through the caller's object table rather than the task context, while `LifecycleWorker` is the bounded sleepable maintenance edge that drains standing projections and footprint violations and invokes the memory manager's pending teardown settlement.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 11 spans object-call and kernel-call providers, but the syscall layer intentionally contains no process-lifecycle composite. Owning the whole surface in lifecycle prevents a kernel composition from mixing halves of creation, control and teardown across unrelated providers; bounded worker rounds make interrupt and call paths constant-cost while keeping sleepable memory and job accounting work out of those paths.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 3032, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
