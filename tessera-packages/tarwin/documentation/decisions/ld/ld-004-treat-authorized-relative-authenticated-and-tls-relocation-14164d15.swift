import DocKit

/// DocKit conversion of `LD-004` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "LD-004 — Treat authorized relative, authenticated and TLS relocation destinations as complete…", path: "tarwin/decisions/ld/ld-004-treat-authorized-relative-authenticated-and-tls-relocation-14164d15")
enum DecisionLD004TreatAuthorizedRelativeAuthenticatedAndTls14164D15 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Treat authorized relative, authenticated and TLS relocation destinations as complete 8-byte slots in file-backed readable, writable, non-executable `PT_LOAD` data. Reject overlap between any two such slots or with an individual feature byte.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Load-time relocation is an initializer for file-backed data, must never write code or another record's destination, and section 7.3 requires cross-table overlap validation without giving a separate slot-file format.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 527, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
