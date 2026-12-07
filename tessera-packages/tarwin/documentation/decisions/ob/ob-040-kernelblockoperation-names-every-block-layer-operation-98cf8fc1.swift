import DocKit

/// DocKit conversion of `OB-040` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "OB-040 — KernelBlockOperation names every block-layer operation: forced (FUA) write, zone…", path: "tarwin/decisions/ob/ob-040-kernelblockoperation-names-every-block-layer-operation-98cf8fc1")
enum DecisionOB040KernelblockoperationNamesEveryBlockLayerOperation98CF8FC1 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `KernelBlockOperation` names every block-layer operation: forced (FUA) write, zone management and atomic write join read, write, flush, discard and write-zeroes, with new operation numbers 6 to 8 in the block trace record.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        OB-032 fixed the block payload before the block layer's operation set (section 21.2) was implemented; tracing a FUA or atomic write as a plain write would hide the durability and atomicity a trace reader is looking for. The record layout and version are unchanged because the operation field already had room.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 430, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
