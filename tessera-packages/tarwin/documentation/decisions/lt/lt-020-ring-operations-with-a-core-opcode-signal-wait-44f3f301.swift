import DocKit

/// DocKit conversion of `LT-020` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "LT-020 — Ring operations with a core opcode (signal wait, timer, channel write, read and call)…", path: "tarwin/decisions/lt/lt-020-ring-operations-with-a-core-opcode-signal-wait-44f3f301")
enum DecisionLT020RingOperationsWithACoreOpcode44F3F301 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Ring operations with a core opcode (signal wait, timer, channel write, read and call) have typed methods that produce exactly that encoding; File and Endpoint I/O have typed methods over namespace one; any other asynchronous call is submitted by its train number through `SubmissionRing.submit(call:…)`, five operands in the record or four plus an A.3 block. The parameter block of a ring `Channel.call` is `ChannelCallBlock`, owned by the caller until the completion.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        IP-011 fixes the record: a call with a core opcode has only that encoding, and every other asynchronous call is its number with its operands in order without the trailing port and key. One generic entry keeps the writer independent of which calls a kernel backend carries (an uncarried call completes `Unsupported`, IP-014), and typed methods exist where LibTessera already validates arguments before a trap, so the ring path refuses the same inputs.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2192, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
