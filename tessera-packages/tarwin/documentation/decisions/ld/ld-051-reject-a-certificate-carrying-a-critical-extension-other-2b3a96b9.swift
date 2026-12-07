import DocKit

/// DocKit conversion of `LD-051` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "LD-051 — Reject a certificate carrying a critical extension other than basicConstraints…", path: "tarwin/decisions/ld/ld-051-reject-a-certificate-carrying-a-critical-extension-other-2b3a96b9")
enum DecisionLD051RejectACertificateCarryingACritical2B3A96B9 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Reject a certificate carrying a critical extension other than basicConstraints, keyUsage or extendedKeyUsage while evaluating code-signing purpose. Unknown noncritical extensions remain ignored, and the recognized purpose extensions continue to require exact DER values.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        IMAGE-WIRE states that certificate purpose still applies to hybrid proof verification. X.509 marks a critical extension as essential to correct certificate use; accepting an unrecognized critical extension would let signed certificate bytes impose or constrain purpose in ways the loader cannot evaluate, while noncritical extensions explicitly carry no such requirement.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1031, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
