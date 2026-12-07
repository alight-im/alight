import DocKit

/// DocKit conversion of `PR-043` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PR-043 — A filter hit's packet reaches the packet helper as a ProbePacket: either the packet's…", path: "tarwin/decisions/pr/pr-043-a-filter-hit-s-packet-reaches-the-packet-9253c118")
enum DecisionPR043AFilterHitSPacketReaches9253C118 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        A filter hit's packet reaches the packet helper as a `ProbePacket`: either the packet's contiguous bytes or an owner pointer with a C-convention reader that answers one bounded big-endian read of 1, 2, 4 or 8 bytes. Both answer alike, a read outside the packet is refused by the reader and the helper returns zero for it, and a hit at a hook without packet access never reaches the owner. The owner and its packet must stay unchanged until the hit ends. `ProbeHelper` lists its cases only outside the kernel image, and the keyed hash keeps its state in one value, so the probe core compiles without allocation.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 27.3 gives packet and endpoint filters packet access, and section 27.2 bounds every access. The network worker holds a packet behind a bounded accessor rather than exposing its storage, so a bytes-only frame would force a copy per filtered packet or a second, unchecked view of the worker's memory. A C-convention reader with an opaque owner carries no closure context, so a hit allocates nothing. The case list is an array and the hash's nested round captured its state on the heap, both of which the allocation-free kernel profile refuses.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 376, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
