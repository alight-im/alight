import DocKit

/// DocKit conversion of `LD-032` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "LD-032 — Enforce X.509 certificate serial-number conformance during strict certificate parsing…", path: "tarwin/decisions/ld/ld-032-enforce-x-509-certificate-serial-number-conformance-during-dc3f7d3b")
enum DecisionLD032EnforceX509CertificateSerialNumberDC3F7D3B {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Enforce X.509 certificate serial-number conformance during strict certificate parsing: the DER INTEGER content is positive, minimally encoded, and no longer than 20 octets. Zero, negative, redundant-leading-zero and overlong serial numbers reject before any certificate-signature evidence is produced.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        X.509/RFC 5280 certificate syntax makes the serial number a positive INTEGER and limits conforming CA serial values to 20 octets. Accepting malformed serials would admit certificates outside the signed-certificate profile even when every later cryptographic check succeeds.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1008, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
