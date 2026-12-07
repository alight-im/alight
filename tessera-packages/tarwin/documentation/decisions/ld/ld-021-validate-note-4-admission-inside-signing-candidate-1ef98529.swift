import DocKit

/// DocKit conversion of `LD-021` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "LD-021 — Validate note 4 admission inside signing-candidate admission against the independently…", path: "tarwin/decisions/ld/ld-021-validate-note-4-admission-inside-signing-candidate-1ef98529")
enum DecisionLD021ValidateNote4AdmissionInsideSigning1EF98529 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Validate note 4 admission inside signing-candidate admission against the independently established current train: a future build train or passed expiry train rejects. The explicit expiry may be earlier than policy but never later than the TIR profile window computed by weekly train succession: 26 trains for app/system, 52 for driver, current only for kernel. Kernel images also require the current TIR version. Signature, certificate-chain and platform-trust validation remain separate.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin section 7.2 requires expiry and train checks before CPU admission, while TIR sections 24.4/24.7 define profile windows and expiry. Earlier validation accepted any three structurally valid versions, so an image could carry an impossible or expired lifetime without rejection. Weekly succession uses Thursday ordinal months rather than fixed week arithmetic.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 879, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
