import DocKit

/// DocKit conversion of `MM-197` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "MM-197 — A copy-on-write snapshot is taken only after…", path: "tarwin/decisions/mm/mm-197-a-copy-on-write-snapshot-is-taken-only-0b06a71c")
enum DecisionMM197ACopyOnWriteSnapshotIs0B06A71C {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        A copy-on-write snapshot is taken only after `MemoryCallContext.revokeWritableTranslations(of:offset:length:)` has taken the write permission off every published translation of the frames behind the parent's range, in every address space and through the object and its shared slices, and completed the shootdown. `Memory.slice` with CopyOnWrite, a private `Memory.map` and a channel capture all call it; a refusal fails the two calls with resource exhaustion and makes the capture copy. The default is correct only where no translations are published, like `revokeCallerTranslations`.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        The snapshot shares frames with its parent and relies on the parent's next write faulting. A translation published writable before the snapshot does not fault, so its owner would change the snapshot. Nothing revoked those translations before; the hook is the one place every snapshot goes through.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1706, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
