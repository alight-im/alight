import DocKit

/// DocKit conversion of `SE-012` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "SE-012 — Keep the attestation verifier’s known boot states in a duplicate-free canonical sorted…", path: "tarwin/decisions/se/se-012-keep-the-attestation-verifier-s-known-boot-states-af758ec8")
enum DecisionSE012KeepTheAttestationVerifierSKnownAF758EC8 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Keep the attestation verifier’s known boot states in a duplicate-free canonical sorted index and answer membership by binary search. A state is the exact five independent §6.4 measurements, named by the measured boot object and mapped to PCRs 8 through 12 on TPM backends or carried in the same order by DICE backends; lexicographic ordering of their opaque 256-bit words is indexing order only, not a semantic ordering of measurements.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin §25.6 requires checking statements against known measurements but does not define their verifier representation. A scan makes verification cost grow with train history; an index keeps each attestation bounded by the measurement being checked while duplicate rejection prevents ambiguous policy input.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 510, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
