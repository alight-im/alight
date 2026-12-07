import DocKit

/// DocKit conversion of `DV-044` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "DV-044 — MSI-X table programming is a serialized masked-write protocol: set the function mask…", path: "tarwin/decisions/dv/dv-044-msi-x-table-programming-is-a-serialized-masked-ad2551b4")
enum DecisionDV044MsiXTableProgrammingIsAAD2551B4 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        MSI-X table programming is a serialized masked-write protocol: set the function mask, write every exact vector entry in ascending table-index order with the architected masked-control word last, read back the complete address/data/control words, and only then enable MSI-X and clear the function mask. Retirement sets the function mask, masks every exact entry, then restores the function; message words are retained while masked and overwritten on reuse. Every platform config/BAR step is synchronous and idempotent, with an uncertain answer retried at the same step.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin §19.2 requires exact atomic MSI/MSI-X allocation but does not specify safe table mutation or retirement ordering. Masking the function and each new entry before writing prevents a partially written message from becoming deliverable; verification catches hardware or racing-driver faults before publication. Retaining masked message words is sufficient because the mask is the delivery gate, while the ascending deterministic order makes retries, recordings and fault injection exact.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1152, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
