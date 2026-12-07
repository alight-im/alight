import DocKit

/// DocKit conversion of `LD-115` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "LD-115 — CPU/train/revocation/signer-matrix checking is named…", path: "tarwin/decisions/ld/ld-115-cpu-train-revocation-signer-matrix-checking-is-named-862fa612")
enum DecisionLD115CpuTrainRevocationSignerMatrixChecking862FA612 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        CPU/train/revocation/signer-matrix checking is named `inspectSigningCandidatePolicyForExecution`, never execution admission by itself. The unqualified execution-admission spelling is reserved for compositions that authenticate the image first; `inspectAuthenticatedSigningCandidateForExecution` is that composition for native images.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin §7 forbids execution on structural validation alone. Leaving a public policy-only helper named as execution admission invites exactly that confusion even when its documentation mentions separate signatures. Making incompleteness visible in the API name is the root fix; callers that need policy reuse remain able to compose it deliberately, while the safe path carries authentication in its name and interface.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1633, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
