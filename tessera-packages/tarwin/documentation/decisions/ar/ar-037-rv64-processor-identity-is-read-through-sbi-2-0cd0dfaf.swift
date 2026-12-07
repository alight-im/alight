import DocKit

/// DocKit conversion of `AR-037` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AR-037 — rv64 processor identity is read through SBI 2.0 BASE function IDs 4, 5 and 6…", path: "tarwin/decisions/ar/ar-037-rv64-processor-identity-is-read-through-sbi-2-0cd0dfaf")
enum DecisionAR037Rv64ProcessorIdentityIsReadThrough0CD0DFAF {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        rv64 processor identity is read through SBI 2.0 BASE function IDs 4, 5 and 6 (`sbi_get_mvendorid`, `sbi_get_marchid`, `sbi_get_mimpid`) because kernel text runs in HS/S-mode and cannot access the machine-mode identity CSRs. The privileged primitive performs all three calls, writes caller-pinned output only after every call succeeds, and exposes zero identity fields as representable machine evidence; any SBI error is no identity.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin §25.8 requires exact CPU-model evidence for the mitigation table, but the values originate in machine mode. The SBI BASE extension is the architectural supervisor-visible source. Complete-success publication prevents a partial triple from matching or missing the wrong mitigation row, while keeping zero valid avoids inventing a second failure channel the architecture does not have.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1563, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
