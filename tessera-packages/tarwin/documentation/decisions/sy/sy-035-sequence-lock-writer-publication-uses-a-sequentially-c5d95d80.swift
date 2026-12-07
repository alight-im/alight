import DocKit

/// DocKit conversion of `SY-035` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "SY-035 — Sequence-lock writer publication uses a sequentially consistent odd-sequence store and…", path: "tarwin/decisions/sy/sy-035-sequence-lock-writer-publication-uses-a-sequentially-c5d95d80")
enum DecisionSY035SequenceLockWriterPublicationUsesAC5D95D80 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Sequence-lock writer publication uses a sequentially consistent odd-sequence store and a release even-sequence store; bounded retry backoff is architecture-neutral exponential invocation shaping with a caller cap, no jitter inside the primitive, and no pause after the final permitted loss. Zero backoff capacity clamps to one pause iteration.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §15.1 requires retrying readers but does not define memory-order minima or retry waiting. The odd edge must order in both directions because mutation after it must not precede publication, while the even edge is ordinary release publication of the finished mutation; using the weaker release store for both would leave the first edge short. Exponential backoff avoids a tight retry stream pulling on the sequence line, but jitter belongs to callers that know CPU/thread placement rather than to a deterministic kernel primitive.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 3030, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
