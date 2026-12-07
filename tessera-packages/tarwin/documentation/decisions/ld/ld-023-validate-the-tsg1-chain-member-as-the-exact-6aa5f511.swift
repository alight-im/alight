import DocKit

/// DocKit conversion of `LD-023` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "LD-023 — Validate the TSG1 chain member as the exact canonical RFC 8785 object…", path: "tarwin/decisions/ld/ld-023-validate-the-tsg1-chain-member-as-the-exact-6aa5f511")
enum DecisionLD023ValidateTheTsg1ChainMemberAs6AA5F511 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Validate the TSG1 chain member as the exact canonical RFC 8785 object `{"ed25519":[...],"mldsa65":[...]}` before accepting a signing candidate. Both arrays must be nonempty, entries must use canonical padded standard Base64, and the final encoded root entries must match. This is structural chain-wire validation only; certificate signatures, subject equality, trust-store authority and validity remain separate.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        TIR section 29.4 fixes the chain object and its two certificate arrays. Previously a malformed or noncanonical chain could be hashed and signed because admission only bounded the TSG1 descriptor. Canonical Base64 equality is sufficient for comparing identical root encodings at this layer; DER-level validation is a later trust-chain step.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 881, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
