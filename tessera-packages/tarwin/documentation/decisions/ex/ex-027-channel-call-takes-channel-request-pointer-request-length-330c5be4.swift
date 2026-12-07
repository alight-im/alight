import DocKit

/// DocKit conversion of `EX-027` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "EX-027 — Channel.call takes (channel, request pointer, request length, request handles pointer…", path: "tarwin/decisions/ex/ex-027-channel-call-takes-channel-request-pointer-request-length-330c5be4")
enum DecisionEX027ChannelCallTakesChannelRequestPointer330C5BE4 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `Channel.call` takes (channel, request pointer, request length, request handles pointer, request handle count, response pointer, response length, response handles pointer, response handle capacity, deadline, port, key). A request shorter than the 24-byte wire header is malformed at the door since it can never carry a transaction id. The provider bounds the handle counts to UInt32 width only; the actual per-message caps are runtime limits the boundary enforces. Reply matching by transaction id, deadline and peer-close completion are boundary semantics.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        The spec fixes the LibTessera signature and the matching behaviour but not the syscall wire shape; flattening the buffers into pointer/length pairs follows the established wire convention.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 709, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
