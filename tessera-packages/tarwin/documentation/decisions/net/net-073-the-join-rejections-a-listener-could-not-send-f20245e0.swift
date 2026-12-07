import DocKit

/// DocKit conversion of `NET-073` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "NET-073 — The join rejections a listener could not send are held in owner-supplied storage, and a…", path: "tarwin/decisions/net/net-073-the-join-rejections-a-listener-could-not-send-f20245e0")
enum DecisionNET073TheJoinRejectionsAListenerCouldF20245E0 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The join rejections a listener could not send are held in owner-supplied storage, and a rejection is kept as what it answers, not as a frame. `TcpJoinReset` is one inline value (the path, the sequence and acknowledgment numbers, the flags, the MP_TCPRST reason and when the listener gives up) that writes its segment through a `PacketWriter` when the transmit path takes it. `TcpJoinResetTable` holds them in words its owner supplies: an open-addressed index, at most half full, closed by backward-shift deletion and hashed with SipHash-1-3 under an owner-drawn key over the peer's address and port and the local address; one chain in admission order, which is both the expiry order and the order in which the pump offers them again; a rejection of a tuple that already has one takes its place as the newest; a full table refuses a new tuple and `move(into:)` carries every rejection, with its name, into larger storage. The listener reaches it through the growing form `TcpJoinResets` until it takes storage from its owner. `tests/TarwinNetTests/TcpJoinResets.swift` checks the written reset against the array encoder for both address families, the table against a model through growth, the listener keeping, re-offering, retiring and expiring rejections, and that one rejection costs the same beside 16 others and beside 65536.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        The listener kept each unsent reset as an array frame in a dictionary keyed by tuple, beside an array of admission order with serial numbers that it compacted when stale entries passed twice the backlog; none of that can exist in the kernel profile (NET-036), and the order array made the pump read entries of resets long gone. A reset is forty to sixty-four bytes that follow entirely from six fields, so holding the fields and writing the frame on demand removes the per-reset allocation and the stale-order compaction at once. The index is keyed because the tuple is chosen by the peer.
        """#)

        DocText("Rejected alternatives").docHeading(1).tocID("rejected-alternatives")

        DocMarkdown(#"""
        Keep the frame bytes inline in the record (larger records for nothing: the frame is a pure function of the fields); share one table with the half-open handshakes (their records, orders and keys differ, and a join rejection must be found by local address as well); a fixed table that drops the oldest rejection when full (the listener already bounds them by its backlog, so the bound stays in one place).
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1976, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.

        The markdown row has more populated cells than the headed Decision and Reason columns; additional cells are preserved under descriptive headings rather than being compressed away.
        """#)
    }
}
