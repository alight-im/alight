import DocKit

/// DocKit conversion of `LD-061` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "LD-061 — Validate both certificate validity time contents during strict X.509 parsing, not only…", path: "tarwin/decisions/ld/ld-061-validate-both-certificate-validity-time-contents-during-171cbab2")
enum DecisionLD061ValidateBothCertificateValidityTimeContents171CBAB2 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Validate both certificate validity time contents during strict X.509 parsing, not only when a caller supplies an evaluation time: each must use the DER seconds-and-Z UTCTime or GeneralizedTime form selected by its tag, with valid calendar fields. The parsed Unix-time comparison remains a separate chain-validation input.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        TIR certificate chains use DER-encoded X.509 certificates. Accepting malformed time contents whenever no instant is supplied admits signed certificate bytes outside DER even though strict parsing already fixes the surrounding Validity structure.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1041, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
