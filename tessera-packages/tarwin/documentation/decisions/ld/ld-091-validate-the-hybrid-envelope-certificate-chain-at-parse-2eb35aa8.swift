import DocKit

/// DocKit conversion of `LD-091` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "LD-091 — Validate the hybrid envelope certificate chain at parse time: the envelope chain region…", path: "tarwin/decisions/ld/ld-091-validate-the-hybrid-envelope-certificate-chain-at-parse-2eb35aa8")
enum DecisionLD091ValidateTheHybridEnvelopeCertificateChain2EB35AA8 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Validate the hybrid envelope certificate chain at parse time: the envelope chain region must parse as a complete CertificateChainJSON object before any signature is accepted, with chain-admission tests covering exact object shape and the common root.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        An envelope whose chain bytes are malformed JSON would otherwise be admitted and only fail deep inside signature verification, splitting the admission decision across layers; validating at parse keeps the wire admission boundary exact.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1222, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
