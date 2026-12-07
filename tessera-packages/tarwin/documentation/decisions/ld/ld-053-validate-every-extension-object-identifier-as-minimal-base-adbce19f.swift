import DocKit

/// DocKit conversion of `LD-053` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "LD-053 — Validate every extension OBJECT IDENTIFIER as minimal base-128 DER content while…", path: "tarwin/decisions/ld/ld-053-validate-every-extension-object-identifier-as-minimal-base-adbce19f")
enum DecisionLD053ValidateEveryExtensionObjectIdentifierAsADBCE19F {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Validate every extension OBJECT IDENTIFIER as minimal base-128 DER content while scanning certificate extensions, including noncritical extensions whose semantics the code-signing purpose profile does not use.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        TIR certificate chains use DER-encoded X.509 certificates. A malformed extension identifier is outside X.509 even when the extension is noncritical or unrecognized; accepting it would weaken strict certificate evidence and make duplicate/unknown-extension processing depend on bytes that are not an identifier at all.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1033, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
