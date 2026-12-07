import DocKit

/// DocKit conversion of `MM-180` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "MM-180 — Compressed-candidate owner-resolution and swap retry examine at most 64 cursor…", path: "tarwin/decisions/mm/mm-180-compressed-candidate-owner-resolution-and-swap-retry-2743e7de")
enum DecisionMM180CompressedCandidateOwnerResolutionAndSwap2743E7DE {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Compressed-candidate owner-resolution and swap retry examine at most 64 cursor candidates in one query or pressure-reclamation step. The limit preserves the original one-shard implementation's worst-case metadata bound even though the pool itself now scales across shards. Correctly provisioned compressed scratch and swap-frame output make per-candidate size failures impossible, so the cap is a bounded defense against invalid composition or device failure rather than a reclamation policy.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Sections 13.7 and 13.10 require cold compressed swap and bounded memory-pressure work but do not state how many failed candidates one step may try. Without a fixed cap, a multi-shard pool could turn one device failure or undersized scratch provision into work proportional to total compressed history; retrying every candidate also offers no semantic benefit when the failure is composition-wide. Keeping the established 64-candidate envelope preserves existing behavior while making cost independent of pool scale.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1598, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
