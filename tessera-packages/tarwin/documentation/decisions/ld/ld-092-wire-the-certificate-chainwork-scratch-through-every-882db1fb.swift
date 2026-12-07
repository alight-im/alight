import DocKit

/// DocKit conversion of `LD-092` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "LD-092 — Wire the certificate chainWork scratch through every authenticated-image verification…", path: "tarwin/decisions/ld/ld-092-wire-the-certificate-chainwork-scratch-through-every-882db1fb")
enum DecisionLD092WireTheCertificateChainworkScratchThrough882DB1FB {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Wire the certificate chainWork scratch through every authenticated-image verification entry point (DebugSDK, W0 Authorization, Stage1), partitioning it into the four disjoint regions CertificateVerification requires, and bound the verification UTC input to Int64 range before conversion.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Main already required the chainWork parameter but no caller supplied it, leaving chain verification without its mandated scratch; the UTC conversion was undefined for out-of-range values.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1223, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
