import DocKit

/// DocKit conversion of `HK-006` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "HK-006 — Hosted fixed metadata footprint charges each live process's complete preallocated…", path: "tarwin/decisions/hk/hk-006-hosted-fixed-metadata-footprint-charges-each-live-process-6ad6aa9b")
enum DecisionHK006HostedFixedMetadataFootprintChargesEach6AD6AA9B {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Hosted fixed metadata footprint charges each live process's complete preallocated handle-table storage directly to that process, because the fixed table memory exists independently of which slots are occupied. Object-header storage uses live reachability families instead: sole-process handle reachability charges exactly one header stride, cross-process sharing, IPC transit and kernel-only or dead references insert a non-process external owner, and ownership is recomputed with memory-object and IPC families.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin §13.13 names handles and objects as charged kernel memory but does not define whether fixed table capacity or object ownership is usage-based. The hosted table is actually allocated at process birth and cannot move, so its full capacity is the exact resident cost. Object headers can move through handles and IPC, so creator or minting-job charging would repeat the ownership failure HK-004 removed; the sole-live-family rule is the narrowest test of memory whose lifetime is tied to one process.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 989, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
