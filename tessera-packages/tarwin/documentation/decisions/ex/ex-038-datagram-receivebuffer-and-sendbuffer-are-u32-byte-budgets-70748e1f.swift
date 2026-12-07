import DocKit

/// DocKit conversion of `EX-038` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "EX-038 — Datagram ReceiveBuffer and SendBuffer are u32 byte budgets, default 1 MiB and capped at…", path: "tarwin/decisions/ex/ex-038-datagram-receivebuffer-and-sendbuffer-are-u32-byte-budgets-70748e1f")
enum DecisionEX038DatagramReceivebufferAndSendbufferAreU3270748E1F {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Datagram ReceiveBuffer and SendBuffer are u32 byte budgets, default 1 MiB and capped at the mailbox implementation maximum of 16 MiB. They are datagram endpoint state from creation onward, so values set before bind persist through bind; destroying the endpoint destroys them. ReceiveErrorQueue has the same creation-owned endpoint lifecycle. The packet-slot count remains fixed at 64. ReceiveBuffer counts queued UDP payload bytes; SendBuffer counts wire bytes held in endpoint egress plus cork state. Resizing never drops already admitted traffic: a shrink only refuses new admission or egress until older traffic drains. Copy-mode sends hand encoded packets onward immediately, so their post-handoff occupancy is zero, but a datagram too large ever to fit the send budget is InvalidArgument rather than silent UDP loss. Stream buffer resizing remains unsupported because stream window scaling is fixed at handshake.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        LibTessera §15.2 fixes only the u32 shape, not units, lifecycle, packet interaction or resizing semantics. Socket convention supplies byte budgets and nondestructive shrinking; separating payload receive bytes from wire egress/cork bytes matches the implementation ownership boundaries without inventing stream window machinery.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 720, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
