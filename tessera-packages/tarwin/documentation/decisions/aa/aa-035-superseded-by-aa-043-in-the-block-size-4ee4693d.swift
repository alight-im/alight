import DocKit

/// DocKit conversion of `AA-035` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AA-035 — Superseded by AA-043 in the block size and level; the permissions and memory type below stand.", path: "tarwin/decisions/aa/aa-035-superseded-by-aa-043-in-the-block-size-4ee4693d")
enum DecisionAA035SupersededByAa043InThe4EE4693D {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Superseded by AA-043 in the block size and level; the permissions and memory type below stand. The aarch64 kernel direct map is published in unpublished upper-half roots as aligned 64 GiB level-one block descriptors wherever a complete aligned physical extent is available. Its encoding is fixed to privileged read-write normal write-back memory with PXN and UXN set (PIIndex 12 under guarded permission indirection), with no executable, user, device or read-only direct-map variant; insertion validates virtual/physical alignment, non-LPA2 48-bit extent overflow, upper-canonical-half wraparound, disjointness from the private table frames, occupancy and table capacity before publishing any new table link.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 13.2 requires 64 GiB blocks for the direct map and section 13.14 requires that map to be non-executable, but neither defines the level-one construction boundary. Using one architectural block per aligned extent avoids thousands of independent 16 KiB leaves while preserving the same privileged permission semantics under both direct and permission-indirect layouts. Direct-map frames may need ordinary writes for memory objects, so read-write is required; user access and execution are never required. All-or-nothing preflight prevents a rejected extent from consuming table frames or becoming a partially published translation.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1502, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
