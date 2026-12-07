import DocKit

/// DocKit conversion of `PR-049` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PR-049 — A map handle passed to Probe.attach is a Memory object handle with Read and Write.", path: "tarwin/decisions/pr/pr-049-a-map-handle-passed-to-probe-attach-is-e6a26b48")
enum DecisionPR049AMapHandlePassedToProbeE6A26B48 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        A map handle passed to `Probe.attach` is a `Memory` object handle with `Read` and `Write`. The kernel pins the object's pages for the life of the attachment and builds the map over them in the shape the signed manifest declares; the memory must hold at least the bytes that shape needs (`ProbeMapBackingPlan`), and one object backs at most one map of an attachment. Array, per-CPU and hash-table maps begin at byte 0. A ring's memory holds the count of records written at byte 0, the count read at byte 64, and the record slots from byte 128; attaching sets both counts to zero. The owning service maps the same memory to read arrays and consume rings, and may pass the handle on.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        The spec defines no probe-map object type or creating call, and says rings go to user space; LibTessera already describes a ring as memory the two sides share. A `Memory` object gives fixed capacity, job accounting, mapping and handle transfer without a second object family. Separate cache lines keep the producer's and the consumer's counts from contending.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 382, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
