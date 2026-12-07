import DocKit

/// DocKit conversion of `HV-002` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "HV-002 — Require confidential-guest attestation; require independent support for the combination…", path: "tarwin/decisions/hv/hv-002-require-confidential-guest-attestation-require-independent-211c74d2")
enum DecisionHV002RequireConfidentialGuestAttestationRequireIndependent211C74D2 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Require confidential-guest attestation; require independent support for the combination of nested and confidential.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Having each mode separately does not prove the combination is isolated.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 314, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
