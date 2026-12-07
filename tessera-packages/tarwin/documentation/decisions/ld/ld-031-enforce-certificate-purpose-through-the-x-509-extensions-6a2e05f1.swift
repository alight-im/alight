import DocKit

/// DocKit conversion of `LD-031` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "LD-031 — Enforce certificate purpose through the X.509 extensions already present in TIR chains…", path: "tarwin/decisions/ld/ld-031-enforce-certificate-purpose-through-the-x-509-extensions-6a2e05f1")
enum DecisionLD031EnforceCertificatePurposeThroughTheX6A2E05F1 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Enforce certificate purpose through the X.509 extensions already present in TIR chains: parse the final extensions field exactly, reject duplicate or malformed extensions, require every non-leaf certificate to be a CA, honor pathLenConstraint against non-self-issued CA certificates below it, require keyCertSign/digitalSignature when keyUsage is present on a CA/leaf, and require extended key usage on either position to permit codeSigning directly or through anyExtendedKeyUsage. Absent usage extensions remain unrestricted as X.509 defines.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        IMAGE-WIRE states that certificate purpose still applies after hybrid proof verification. Accepting CA or leaf certificates whose extensions forbid the relevant use would let cryptographically valid chains authorize code outside their issued purpose; absent extensions must not become stricter than the certificate format itself.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 887, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
