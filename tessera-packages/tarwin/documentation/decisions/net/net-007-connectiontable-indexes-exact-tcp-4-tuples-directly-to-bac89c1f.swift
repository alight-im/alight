import DocKit

/// DocKit conversion of `NET-007` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "NET-007 — ConnectionTable indexes exact TCP 4-tuples directly to fixed slots and keeps free slots…", path: "tarwin/decisions/net/net-007-connectiontable-indexes-exact-tcp-4-tuples-directly-to-bac89c1f")
enum DecisionNET007ConnectiontableIndexesExactTcp4TuplesBAC89C1F {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `ConnectionTable` indexes exact TCP 4-tuples directly to fixed slots and keeps free slots on a bounded recycling stack. Input demux, insertion and removal are constant-time operations inside the caller-fixed connection capacity; slot generation continues to invalidate stale ids on reuse.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin §21 requires kernel fast-path transport while the workspace performance rule forbids packet input whose cost grows with unrelated connections. A tuple index is the ordinary demux structure; bounded slot storage preserves the kernel memory cap while making one packet's lookup independent of connection count.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 573, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
