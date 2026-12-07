import DocKit

/// DocKit conversion of `MM-157` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "MM-157 — Pressure/jetsam victim candidates live in a caller-owned fixed index with one…", path: "tarwin/decisions/mm/mm-157-pressure-jetsam-victim-candidates-live-in-a-caller-6dff6b3e")
enum DecisionMM157PressureJetsamVictimCandidatesLiveIn6DFF6B3E {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Pressure/jetsam victim candidates live in a caller-owned fixed index with one footprint-ordered AVL tree for each non-system-critical band. Tree keys order footprint ascending and invert koid order inside equal footprints, so the rightmost node is exactly the largest-footprint/lowest-koid victim required by iterative selection. Exact duplicate-koid admission uses doubly linked hash chains whose bucket heads are distributed through the fixed slots; process owners store generation-validated tokens for update and removal. Band 6 is unrepresentable in the victim index. Pressure signalling traverses bands lowest-first and each tree in reverse priority order; that pass may present but never mutate candidates, keeping its cost proportional to recipients rather than fixed-table capacity.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §13.10 requires pressure signals starting with the lowest bands and jetsam from the lowest band upward, largest footprint first, and forbids system-critical victims, while Tarwin's performance rule forbids victim selection, signal ordering or footprint/band publication cost proportional to accumulated process history. §8.2 forbids implicit allocation, so AVL links, hash-chain links, bucket heads and the free list all live in caller-owned slots. The inverted tie order is index representation only, not a semantic change: it makes the right spine the exact victim and reverse traversal the exact priority order without a secondary same-footprint scan.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1246, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
