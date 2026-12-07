import DocKit

/// DocKit conversion of `HK-007` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "HK-007 — Hosted process metadata footprint charges the fixed per-process thread-slot table…", path: "tarwin/decisions/hk/hk-007-hosted-process-metadata-footprint-charges-the-fixed-per-471e6efb")
enum DecisionHK007HostedProcessMetadataFootprintChargesThe471E6EFB {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Hosted process metadata footprint charges the fixed per-process thread-slot table, `ProcessExecution` storage, and user-space decision records directly to their owning live process: the thread slots and execution record are allocated with the process, and the hosted user-space box preallocates its `UserAddressSpace`, 128 mapping records and 32 reservation records for the process lifetime. These inputs use direct process ownership because they cannot move through handles or IPC; object headers continue to use HK-006 reachability families.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin §13.13 requires kernel memory charged to processes but does not enumerate this hosted composition's fixed process metadata. These allocations are not speculative capacity: they exist from process birth whether or not threads or mappings use every slot. Direct ownership is exact because process cleanup destroys the same storage, unlike movable object headers whose ownership must follow live reachability.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 990, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
