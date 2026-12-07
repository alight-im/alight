import DocKit

/// DocKit conversion of `LD-041` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "LD-041 — Carry exact hybrid-signature validity outcomes at the TSG1 cryptographic boundary: a…", path: "tarwin/decisions/ld/ld-041-carry-exact-hybrid-signature-validity-outcomes-at-the-33330ea9")
enum DecisionLD041CarryExactHybridSignatureValidityOutcomes33330EA9 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Carry exact hybrid-signature validity outcomes at the TSG1 cryptographic boundary: a structurally valid envelope whose Ed25519 or ML-DSA-65 proof fails against independently trusted keys produces `signatureInvalid`, the `TIR-RT-0401` admission cause; malformed envelopes, malformed caller evidence and insufficient verification workspace remain generic invalid results. The Boolean wrapper is preserved, and W0 boot-set/image authentication uses the same boundary rather than duplicating primitive composition.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin §7.2 requires signature-validity admission to use `TIR-RT-0401`. A Boolean cryptographic check loses that mandated cause, while treating malformed wire input or caller evidence as a signature failure would misreport it; separating those results preserves exact evidence without changing the existing admission API shape.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1021, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
