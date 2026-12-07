import DocKit

/// DocKit conversion of `KC-007` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "KC-007 — kcore's sequence lock carries writer mutual exclusion in bit zero of the sequence word…", path: "tarwin/decisions/kc/kc-007-kcore-s-sequence-lock-carries-writer-mutual-exclusion-41f0b820")
enum DecisionKC007KcoreSSequenceLockCarriesWriter41F0B820 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        kcore's sequence lock carries writer mutual exclusion in bit zero of the sequence word rather than requiring a separate writer lock. Writers move an even sequence to the next odd value with an acquire compare-exchange and publish with a release increment; readers use an acquire begin and a seq-cst validation load. Reader bodies are bounded copy-out transactions, never references into protected storage.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 15.1 names SeqLock but does not fix writer exclusion or ordering. A separate lock would double the synchronization state needed for a primitive intended for short any-context sections; the acquire/release publication pair is sufficient for the writer edge, while validation needs seq-cst because acquire alone is only a one-way barrier and cannot prove the protected reads preceded validation.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1470, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
