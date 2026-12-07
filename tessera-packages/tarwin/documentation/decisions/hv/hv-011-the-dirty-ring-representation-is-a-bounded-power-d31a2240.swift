import DocKit

/// DocKit conversion of `HV-011` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "HV-011 — The dirty-ring representation is a bounded power-of-two ring of (guest page, monotonic…", path: "tarwin/decisions/hv/hv-011-the-dirty-ring-representation-is-a-bounded-power-d31a2240")
enum DecisionHV011TheDirtyRingRepresentationIsAD31A2240 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The dirty-ring representation is a bounded power-of-two ring of (guest page, monotonic sequence) entries in caller-owned storage, with 64 to 65,536 entries. Producers preflight an entire contiguous write interval before publishing any entry; a full ring refuses the write and the page remains write-trapped. Consumers copy a copied frontier, emission consumes an entry only after acceptance, and sequence corruption seals the ring.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 23.3 permits a bitmap or a dirty ring but does not define ring overflow or consumer failure semantics. Dirty information is required for correct snapshots and migration, so overwrite, partial publication and post-corruption continuation are all invalid; backpressure is the only lossless behavior. The shared-ring size limits keep the representation bounded and allocation-free.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1196, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
