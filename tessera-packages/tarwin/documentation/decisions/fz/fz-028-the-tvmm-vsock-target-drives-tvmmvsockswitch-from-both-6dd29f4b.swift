import DocKit

/// DocKit conversion of `FZ-028` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "FZ-028 — The tvmm-vsock target drives TvmmVsockSwitch from both sides and is itself the…", path: "tarwin/decisions/fz/fz-028-the-tvmm-vsock-target-drives-tvmmvsockswitch-from-both-6dd29f4b")
enum DecisionFZ028TheTvmmVsockTargetDrivesTvmmvsockswitch6DD29F4B {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The `tvmm-vsock` target drives `TvmmVsockSwitch` from both sides and is itself the `TvmmVsockStreams`: a host of numbered streams whose state the script changes (connect stands or is refused, write capacity, bytes supplied, end, failing read or write) and which judges every call the switch makes on a stream, and a guest that keeps its own table of connections, the credit it granted, the bytes it sent and the resets it is owed. Packets pass the harness's own copy of the device's envelope check (VM-016) first, since the switch is only ever given those. Four choices: (1) the host port of a connection the host offered is not asserted; the guest learns it from the request it reads, and a packet naming a port nothing else explains while a request is unread is treated as a guess, after which that offer is judged for safety only. (2) Where the outcome depends on an order the guest cannot observe (a packet sent before the answer was read, a reset carrying a false count, a stream whose read reports more than was asked), the connection is marked ambiguous: its bytes and resets are still checked as allowed, no longer as owed. (3) A reset is owed for every packet of no connection and every connection the switch ended, and none for one the guest reset itself; a transmit may be held only when at least the stray limit of resets is unread. (4) Liveness is judged at the end only, with a careful host that signals exactly what the switch watches and a guest that reads; `receivePacket` answering that it has nothing while its notice says otherwise is accepted. (5) Connections of messages (VM-056) are judged by the message: the host is given exactly the oldest message the guest ended, whole, and takes it or not by its room; a message with no bytes and one the guest never ends reach nobody; a host message is read only when the one before it was given to its end, is at most the guest's buffer, and reaches the guest as its bytes in order with the end marked on the last packet and nowhere else; one longer than was asked fails the read and must end the connection. A packet of the other kind on a connection breaks it. The host may offer a stream of messages whether or not the guest negotiated them, as `TVMMLinux` does; a packet of an unnegotiated kind is its own failure (`unnegotiated-kind-sent`) and is then judged as any other. Edges combine the operation with the connection's phase and shutdown state so the engine keeps inputs that reach a new state, not only a new call.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Sections 24.3 and 25.2 make the guest of tvmm untrusted, and VM-054 puts all connection state in the switch, behind a device that only validates the envelope; neither says how to judge a switch whose two peers are both arbitrary. Asserting an implementation constant (the first own port, the packet size cap) would break on tuning, so the model learns ports and bounds data by credit and the offered buffer only (tests `TvmmVsockFuzzTests`; `tarwin-fuzz --target tvmm-vsock`, in `--benchmark`).
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2676, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
