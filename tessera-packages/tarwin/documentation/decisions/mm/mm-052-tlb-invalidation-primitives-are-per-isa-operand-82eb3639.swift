import DocKit

/// DocKit conversion of `MM-052` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "MM-052 — TLB invalidation primitives are per-ISA operand constructors plus generation-driven…", path: "tarwin/decisions/mm/mm-052-tlb-invalidation-primitives-are-per-isa-operand-82eb3639")
enum DecisionMM052TlbInvalidationPrimitivesArePerIsa82EB3639 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        TLB invalidation primitives are per-ISA operand constructors plus generation-driven selective predicates: aarch64 TLBI operand layout (ASID[63:48], VA[55:12] in [43:0], TTL zero, vale1is leaf-exact), x64 INVLPG canonical-address validation and INVPCID descriptor pairs, rv64 SFENCE.VMA rs1/rs2 operand validation. The stale-leaf predicates return nil while the generation is unchanged or the leaf encoding still matches, and the narrowest single-page operand otherwise. Cross-core shootdown coordination, instruction encoding and barrier ordering are composition-layer work.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        MM-051 leaves the invalidation decision exact but says nothing about what the architecture layer executes. Operand construction is where misalignment, non-canonical or wrong-scope input must fail closed; selective single-page invalidation follows because a generation change with a matching leaf encoding never justifies even one spurious invalidation.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 643, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
