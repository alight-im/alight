import DocKit

/// DocKit conversion of `TA-004` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "TA-004 — Lifecycle termination is itself a fixed, exactly-once publication edge: accepting…", path: "tarwin/decisions/ta/ta-004-lifecycle-termination-is-itself-a-fixed-exactly-once-df73484e")
enum DecisionTA004LifecycleTerminationIsItselfAFixedDF73484E {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Lifecycle termination is itself a fixed, exactly-once publication edge: accepting retirement links the process record into a FIFO death-publication chain, and the record cannot recycle until that publication drains even after pressure retirement and memory teardown finish. Popping unlinks the chain node but keeps its publication bit until the consumer returns, so memory or pressure completion cannot recycle the slot underneath an in-flight removal. The single lifecycle worker drains the chain after the standing work of its round and removes the exact never-reused process koid from the scheduler/I/O projection. Consumer-taking lifecycle generics accept noncopyable consumers so the projection itself can be that consumer.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §11.5 makes process teardown exact but does not say when downstream policy state dies. Removing it in the termination callback can be overtaken by a standing application that had already validated the live token; removing it only in a bounded worker after that worker's in-flight application closes the race without sleeping in the any-context termination path. Holding the fixed record until publication prevents a recycled slot from inheriting or losing the death notice, while koid nonreuse makes removal exact without retaining historical tombstones. Tests: `LifecycleIndexTests.testTerminationPublicationRemovesPolicyInDeathOrderBeforeRecycling`, `testTerminationPublicationWaitsForMemoryTeardownBeforeRecycling`; benchmark: `testTerminationDrainBenchmarkWithLargeUnrelatedPopulation`.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 3099, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
