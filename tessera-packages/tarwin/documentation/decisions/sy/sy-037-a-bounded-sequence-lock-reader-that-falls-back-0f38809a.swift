import DocKit

/// DocKit conversion of `SY-037` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "SY-037 — A bounded sequence-lock reader that falls back to writer exclusion in a lock shared…", path: "tarwin/decisions/sy/sy-037-a-bounded-sequence-lock-reader-that-falls-back-0f38809a")
enum DecisionSY037ABoundedSequenceLockReaderThat0F38809A {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        A bounded sequence-lock reader that falls back to writer exclusion in a lock shared with interrupt context enters that exclusion through `withReaderExclusionInterrupts` (or `readInterrupts`), whose caller-supplied mask runs before the writer gate is taken and whose matching restore runs after it is released. The sequence fast path never masks because it takes no gate.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        A lower-priority fallback reader holding the writer gate unmasked could be interrupted on the same CPU by a writer or fallback reader that then spun forever on the lock its victim already held. Masking only the fallback preserves the lock-free fast path while giving the terminal copy the same interrupt discipline as the writer forms. Tests: `BoundedSeqLockTests` interrupt reader-exclusion and read cases.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 244, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
