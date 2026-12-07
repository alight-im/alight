import DocKit

/// DocKit conversion of `AR-009` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AR-009 — rv64 finished roots carry their Sv48/Sv57 construction mode into SATP encoding and activation.", path: "tarwin/decisions/ar/ar-009-rv64-finished-roots-carry-their-sv48-sv57-construction-3a33cf45")
enum DecisionAR009Rv64FinishedRootsCarryTheirSv483A33CF45 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        rv64 finished roots carry their Sv48/Sv57 construction mode into SATP encoding and activation. The two-argument physical-root activation remains the Sv48 baseline, while finished-root activation never silently degrades an Sv57 root to Sv48.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 13.1 makes Sv48 mandatory and Sv57 optional. A root's mode is structural: the walk depth and SATP mode bits must match or translation is architecturally wrong. Carrying the mode in the finished descriptor removes a boolean replication error at every switch while preserving the explicit physical-root baseline interface.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1327, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
