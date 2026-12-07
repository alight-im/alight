import DocKit

/// DocKit conversion of `LD-119` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "LD-119 — Execution admission distinguishes two refusals of a signed image before any certificate is read.", path: "tarwin/decisions/ld/ld-119-execution-admission-distinguishes-two-refusals-of-a-signed-cd7a4e75")
enum DecisionLD119ExecutionAdmissionDistinguishesTwoRefusalsOfCD7A4E75 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Execution admission distinguishes two refusals of a signed image before any certificate is read. An image whose structure the Tessera profile does not accept is `invalid` and produces no runtime report. An image whose structure is accepted but whose build-identifier note is not the digest of its bytes is `signatureInvalid` (`TIR-RT-0401`): content changed after signing. Structural checks run first and unchanged, so a change that also breaks structure stays `invalid`. Callers that only ask whether an image parses (`parsedSigningCandidate`, CPU-support inspection) still get no image in both cases.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §7.2 step 1 names `TIR-RT-0401` for signature validity and gives no cause for an altered image. The signature covers the build identifier, and the build identifier is the digest of every other byte, so a digest mismatch is exactly a signature that does not verify for these bytes; reporting it as a malformed image gave the canonical tampering case no report at all (found by `tarwin-loader/tests/LoaderExecutionProbe`). The digest is the one already computed for admission, so the refusal costs nothing extra.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1639, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
