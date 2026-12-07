import DocKit

/// DocKit conversion of `DV-070` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "DV-070 — Traditional virtio-balloon page ownership is an exact driver ledger independent of…", path: "tarwin/decisions/dv/dv-070-traditional-virtio-balloon-page-ownership-is-an-exact-0c768db6")
enum DecisionDV070TraditionalVirtioBalloonPageOwnershipIs0C768DB6 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Traditional virtio-balloon page ownership is an exact driver ledger independent of queue storage: physical addresses must be 4 KiB aligned and fit the virtio UInt32 PFN wire form before publication, duplicates and already tracked pages are malformed, queue publication is an atomic closure whose failure rolls ownership back, acknowledgement tokens are exact and single-use, `actual` changes only at acknowledgement, and outstanding inflates count against the UInt32 page ceiling before new inflation is admitted.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        The virtio specification defines PFN encoding and the acknowledgement points at which pages may be used, but not how a driver proves those ordering rules across multiple batches or a failed ring submission. Exact ledger ownership keeps a malformed batch or a lost publication from silently making host-owned memory usable; counting outstanding inflates prevents acknowledgements that could never be represented in the mandated UInt32 `actual` configuration field.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1554, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
