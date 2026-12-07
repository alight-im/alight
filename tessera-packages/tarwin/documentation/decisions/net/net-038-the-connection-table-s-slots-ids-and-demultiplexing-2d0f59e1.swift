import DocKit

/// DocKit conversion of `NET-038` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "NET-038 — The connection table's slots, ids and demultiplexing index are FlowTable, in…", path: "tarwin/decisions/net/net-038-the-connection-table-s-slots-ids-and-demultiplexing-2d0f59e1")
enum DecisionNET038TheConnectionTableSSlotsIds2D0F59E1 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The connection table's slots, ids and demultiplexing index are `FlowTable`, in owner-supplied words: per slot a 32-bit generation and the stream's 4-tuple held inline (`TcpFlow`: two `NetAddress` values and the ports), free slots chained through the entries, and an open-addressed index of slot names kept at most half full with backward-shift deletion. A stream's id stays slot in the low 32 bits and generation above. The index hash is SipHash-1-3 over the tuple's five words under a 128-bit key given at formatting; `NetWorker` draws it from its entropy source and passes it through `NetPump(capacity:demuxKey:)`. `move(into:)` carries every stream to the same slot with its generation, so growth keeps every id valid and every stale id stale. `ConnectionTable` keeps the connections, one per slot, beside the table.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        The 4-tuple does not fit `WordMap`'s 64-bit key, and the tuple is already in the slot entry, so the index stores only slot names and compares against the entry. Remote peers choose the remote address and port: an unkeyed hash would let them build one long probe run and turn every input packet into a scan, which §21.1's fast paths and the constant-cost demultiplexing benchmark forbid; the dictionary this replaces was keyed only on hosts where the standard library seeds its hasher. SipHash-1-3 is that hasher's function, costs seven rounds for a tuple and needs no tables. Ids embed slots, so a move that renumbered slots would invalidate every armed timer and endpoint binding.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1941, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
