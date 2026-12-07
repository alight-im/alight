import DocKit

/// DocKit conversion of `MM-053` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "MM-053 — Stage-2 invalidation primitives mirror the MM-052 stage-1 discipline: aarch64 IPAS2E1IS…", path: "tarwin/decisions/mm/mm-053-stage-2-invalidation-primitives-mirror-the-mm-052-0c86f0e6")
enum DecisionMM053Stage2InvalidationPrimitivesMirrorThe0C86F0E6 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Stage-2 invalidation primitives mirror the MM-052 stage-1 discipline: aarch64 IPAS2E1IS leaf-exact operand (IPA[55:12] in [43:0], 36-bit IPA cap) and zero-operand VMALLS12E1IS, x64 INVEPT single-context descriptor validated against the four-level WB EPTP form (low bits exactly walk-3/type-6, no A/D) and zero-descriptor all-contexts, rv64 HFENCE.GVMA guest-physical/VMID operand validation with zero-zero broadcast. INVVPID is stage-1-in-guest state and outside the guest-physical surface.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §23-24 retire guest extents only after invalidation, but the table builders carry no invalidation operands; as in MM-052, operand construction is where misalignment, wrong scope or malformed EPTP input must fail closed. Barrier ordering and cross-core coordination stay composition work.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 644, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
