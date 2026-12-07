import DocKit

/// DocKit conversion of `MM-127` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "MM-127 — Memory-call user copies cross the composition boundary through caller-owned raw buffers…", path: "tarwin/decisions/mm/mm-127-memory-call-user-copies-cross-the-composition-boundary-d21e4084")
enum DecisionMM127MemoryCallUserCopiesCrossTheD21E4084 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Memory-call user copies cross the composition boundary through caller-owned raw buffers and fixed 512-byte inline chunks; MemoryInfo and query serialization write fixed wire storage rather than byte arrays. Unmap ownership accounting is reported fragment-by-fragment by the address-space removal callback, and internal-object audit/cleanup uses visitors over fixed records.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §8.2 forbids implicit allocation in kernel collections and operations. Copy or unmap length is caller-controlled, so heap arrays would make kernel work and peak memory proportional to user input; fixed inline storage keeps the wire little-endian and bounded while the removal callback preserves exact accounting after translations have been revoked and before backing cleanup.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1058, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
