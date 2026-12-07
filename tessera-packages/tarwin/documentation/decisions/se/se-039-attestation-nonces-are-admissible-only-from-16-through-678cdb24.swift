import DocKit

/// DocKit conversion of `SE-039` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "SE-039 — Attestation nonces are admissible only from 16 through 64 bytes.", path: "tarwin/decisions/se/se-039-attestation-nonces-are-admissible-only-from-16-through-678cdb24")
enum DecisionSE039AttestationNoncesAreAdmissibleOnlyFrom678CDB24 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Attestation nonces are admissible only from 16 through 64 bytes. The canonical transcript sizing/write boundary, statement production and both verifier fronts apply the same rule before any cryptographic backend runs; exact nonce equality remains a separate verifier check.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin §25.6 requires a nonce but does not define its challenge size or a bound. Sixteen bytes is the minimum 128-bit challenge space appropriate for remote attestation, while 64 bytes covers digest-sized TPM/DICE challenges without letting a challenger make transcript construction and service memory use unbounded. Enforcing the rule at the transcript boundary as well as the policy fronts prevents one caller from bypassing it through a lower-level composition.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1590, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
