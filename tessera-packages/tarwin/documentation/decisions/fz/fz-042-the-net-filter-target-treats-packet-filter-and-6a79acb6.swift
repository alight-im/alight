import DocKit

/// DocKit conversion of `FZ-042` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "FZ-042 — The net-filter target treats packet-filter and endpoint-filter packet access as a…", path: "tarwin/decisions/fz/fz-042-the-net-filter-target-treats-packet-filter-and-6a79acb6")
enum DecisionFZ042TheNetFilterTargetTreatsPacket6A79ACB6 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The `net-filter` target treats packet-filter and endpoint-filter packet access as a hostile-input boundary of its own. Inputs carry empty or arbitrary packet bytes and four read requests, each either raw `UInt64` index/width words or boundary-shaped words that keep mutations at exact fits, one-past-end positions and invalid widths. The harness independently computes the only acceptable network-order integer and validates the scalar context lanes and packet length. It does not treat a malformed packet as refuse-before-hook input: sections 21.3 and 27.3 place the filter at the packet path, so even malformed traffic is a hit whose bytes may be inspected only through bounded reads.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Sections 27.3 and 34.1 require packet-filter and endpoint-filter negative coverage, but do not state the helper's integer encoding or failure shape. Network order is the packet path's existing byte order, and a defined miss for bad geometry is the only verdict compatible with a no-fault probe helper: partial evidence or a trap would let a packet influence state outside the hook. The input is bounded at 256 packet bytes because wider reads have no additional boundary cases beyond the end geometry; indexes and widths themselves remain full 64-bit hostile inputs. Tests `NetFilterFuzzTests`; target `tarwin-fuzz --target net-filter`.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2890, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
