import DocKit

/// DocKit conversion of `PR-014` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PR-014 — Probe-map operations that can mutate backing state are mutating even when the bytes…", path: "tarwin/decisions/pr/pr-014-probe-map-operations-that-can-mutate-backing-state-c7e3ee7d")
enum DecisionPR014ProbeMapOperationsThatCanMutateC7E3EE7D {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Probe-map operations that can mutate backing state are `mutating` even when the bytes live in composition-supplied fixed storage. Array stores and every hash-table operation require an exclusive mutable borrow of the noncopyable map owner; loads and canonical validation remain immutable borrows.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 27.2 requires defined semantics and fixed probe-map state but does not choose Swift ownership for backing memory mediated through unsafe storage. If mutation is available through an immutable borrow, two hook paths can share the owner and race or interleave a multi-byte helper operation while each individual access type-checks. Swift exclusivity is not the kernel inter-CPU lock, but making mutation mutating removes the false immutable-sharing contract and forces the composition to place the map behind its single exclusive owner.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 345, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
