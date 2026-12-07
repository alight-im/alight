import DocKit

/// DocKit conversion of `IP-080` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "IP-080 — In the native kernel the handles of a direct call or reply (up to 4, §16.4 rule 3)…", path: "tarwin/decisions/ip/ip-080-in-the-native-kernel-the-handles-of-a-c847e123")
enum DecisionIP080InTheNativeKernelTheHandlesC847E123 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        In the native kernel the handles of a direct call or reply (up to 4, §16.4 rule 3) travel in the receiving thread's message area: `ServiceArea.transit` is storage for 4 `ObjectGrant`s per thread slot in `KernelServiceAreas`. The sender, holding its own table, moves the handles out of it into that storage at the switch; the thread the area belongs to installs them in its own process's table, all or none, when it runs (`ServiceTransit.install`). When that table has no room: a `Channel.call` fails with `TooManyHandles` and the reply's handles are closed, as on the channel path; a `Service.receive` fails with `TooManyHandles`, the request stays in the thread's area and is returned by that thread's next `Service.receive` on the same end once there is room and the buffers fit it (`BufferTooSmall` otherwise), while a `Service.receive` on another end or a `Channel.call` by that thread fails with `BadState`. The thread keeps a reference to the end for that time; when the call the request came with is no longer being served (its deadline passed or an end closed), the thread's next `Service.receive` or `Channel.call` drops the request and closes its handles before going on. A call that ends before its caller took a direct reply closes the reply's handles, and `KernelServiceAreas.discard(slot:retire:)`, which a kernel calls when a thread ends, closes what is still in that thread's area.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §16.4 rule 3 has messages of up to 128 bytes and 4 handles travel in registers and a per-thread message area with no copy through kernel buffers, and IP-065 sent every message with a handle through the channel's queue because a system call cannot lock the other process's table. Installing on the receiving thread needs only that thread's own table lock, so the lock order is unchanged and the message area holds the capability itself between the two tables, never a name. A request cannot be handed back to a queue behind messages that arrived after it, and the caller is already blocked on the thread it switched to, so the request stays with that thread; refusing its other receives keeps one message per area. Verified by `ServiceTransitTests`, `ServiceContextTests` (direct switch with one and four handles, a full table on either side, a retained request whose call ended, discard) and `ServiceContextBenchmarkTests` (a round trip carrying a handle, 16 against 8,192 bound services).
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2541, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
