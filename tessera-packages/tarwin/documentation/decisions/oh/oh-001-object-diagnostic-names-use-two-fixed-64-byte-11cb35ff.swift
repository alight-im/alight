import DocKit

/// DocKit conversion of `OH-001` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "OH-001 — Object diagnostic names use two fixed 64-byte publication buffers selected by one…", path: "tarwin/decisions/oh/oh-001-object-diagnostic-names-use-two-fixed-64-byte-11cb35ff")
enum DecisionOH001ObjectDiagnosticNamesUseTwoFixed11CB35FF {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Object diagnostic names use two fixed 64-byte publication buffers selected by one atomic publication word that also carries the exact length and publication generation. A serialized writer fills only the inactive buffer, stores its payload completely, and then publishes the new buffer, size and generation in one atomic edge. A reader snapshots the active buffer, validates the unchanged generation before touching its destination, and retries only when another publication has already completed.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Object headers are AnyContext and object names are diagnostic evidence, so a reader must never wait behind a writer interrupted in the middle of a seqlock update. The old even/odd seqlock made an in-progress writer part of every reader's progress condition even though the reader needed only the last complete name. Double publication preserves exact whole-name snapshots and fixed storage while making reader progress independent of an interrupted writer; writer serialization remains only to keep concurrent set operations from mixing payload words. Tests: `LifetimeTests.testDiagnosticNameReturnsFullLengthAndTruncatesOnlyTheCopy`, `testConcurrentDiagnosticNameReadersObserveOnlyCompletePublications`.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 182, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
