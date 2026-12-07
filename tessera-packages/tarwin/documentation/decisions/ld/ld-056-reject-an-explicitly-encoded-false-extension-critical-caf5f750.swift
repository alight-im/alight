import DocKit

/// DocKit conversion of `LD-056` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "LD-056 — Reject an explicitly encoded false extension critical BOOLEAN while retaining X.509’s…", path: "tarwin/decisions/ld/ld-056-reject-an-explicitly-encoded-false-extension-critical-caf5f750")
enum DecisionLD056RejectAnExplicitlyEncodedFalseExtensionCAF5F750 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Reject an explicitly encoded false extension `critical` BOOLEAN while retaining X.509’s absent-default noncritical semantics.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        TIR certificate chains are DER X.509 certificates. Extension `critical` is `DEFAULT FALSE`, and DER does not encode a defaulted value; accepting the explicit false form admits bytes outside DER even when the resulting criticality is unchanged.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1036, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
