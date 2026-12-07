import DocKit

/// DocKit conversion of `ST-007` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "ST-007 — TRFS kernel Node payloads carry the trusted nonzero volume identity, mount incarnation…", path: "tarwin/decisions/st/st-007-trfs-kernel-node-payloads-carry-the-trusted-nonzero-233a0436")
enum DecisionST007TrfsKernelNodePayloadsCarryThe233A0436 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        TRFS kernel Node payloads carry the trusted nonzero volume identity, mount incarnation, volume-local object ID and rights mask. Object IDs are their own creation generation because v1 allocates each inode ID once and never reuses it; lookup, enumeration and mutation reauthenticate that object in the current mount rather than trusting a path. The object/handle layer must treat the payload as kernel-private and never serialize it as user authority.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin §20.4 makes Nodes capabilities but TRFS v1 does not define their in-kernel payload. Volume plus mount identity prevents stale or cross-volume object numbers from becoming authority, while v1's allocation-index IDs are the only object-generation evidence present in the format. Keeping serialization out of the payload preserves capability-only authority without duplicating the handle table owned by tarwin-object.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1365, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
