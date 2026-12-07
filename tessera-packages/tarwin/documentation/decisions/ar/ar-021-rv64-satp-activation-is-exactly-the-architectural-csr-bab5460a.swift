import DocKit

/// DocKit conversion of `AR-021` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AR-021 — rv64 SATP activation is exactly the architectural CSR write.", path: "tarwin/decisions/ar/ar-021-rv64-satp-activation-is-exactly-the-architectural-csr-bab5460a")
enum DecisionAR021Rv64SatpActivationIsExactlyTheBAB5460A {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        rv64 SATP activation is exactly the architectural CSR write. ASID-aware switches do not execute a hidden whole-context SFENCE.VMA; the memory composition invokes the explicit invalidation primitive only when it reuses an ASID, changes translation mode or lacks uniqueness evidence.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 18.3 requires ASIDs to avoid flushes on switches. A universal fence after every SATP write erased that architecture-specific benefit while duplicating invalidation policy the composition already owns. Keeping the primitive exact mirrors the x64 explicit PCID/no-flush boundary and leaves correctness evidence where ASID lifetime is known.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1351, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
