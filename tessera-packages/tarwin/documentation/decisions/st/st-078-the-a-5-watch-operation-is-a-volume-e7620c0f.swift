import DocKit

/// DocKit conversion of `ST-078` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "ST-078 — The A.5 watch operation is a volume-wide long-poll subscription, not a request for the…", path: "tarwin/decisions/st/st-078-the-a-5-watch-operation-is-a-volume-e7620c0f")
enum DecisionST078TheA5WatchOperationIsE7620C0F {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The A.5 `watch` operation is a volume-wide long-poll subscription, not a request for the kernel's mediation of one operation: when the first kernel Watch of a server mount is minted, the mount lazily publishes at most one `watch` request for the volume root with a dedicated writable stage, re-arms it after every event batch, and never shares that stage's backing with the operation stages. A successful completion holds packed server-event records: u16 size (a multiple of 8, at least 24), u16 mask, u16 name count (0...255), u16 rename cookie, u64 subject node at offset 8, u64 object at offset 16, then name bytes and zero padding from offset 24. `object` is the file or immediate directory whose watches may learn the event; `node` is the node that changed. The mask bits are LibTessera's five event bits, a rename exactly carries a nonzero cookie, and a record with mask zero is exactly the 24-byte overflow record. Errors or an empty successful completion end the optional service without faulting the volume; malformed bytes, a partial record, nonzero padding, an impossible name or bad cookie are protocol damage and end the volume. A server must not report the effects of requests the kernel mediated; those are already posted by the kernel. This supersedes ST-066(f) only where it said the wire's `watch` is never asked. Recursive watches still rescan rather than receiving guessed ancestry because the wire names no parent chain.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Appendix A.5 names a `watch` operation but gives no event stream or subscription shape. A single long-poll request preserves the one-server/one-volume capability boundary and avoids one ring request per kernel Watch, while a dedicated stage keeps an always-outstanding subscription from conflicting with ordinary input and output shares. Making the service optional keeps read-only and simple removable-media servers implementable; making malformed events fatal follows the same rule as every other impossible server answer. The direct object field lets the kernel route exactly the fact it is given, but it does not prove ancestry, so recursive watches must rescan as they already do for server-mediated changes.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1356, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
