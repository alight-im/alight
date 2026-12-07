import DocKit

/// DocKit conversion of `OB-029` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "OB-029 — A GDB m memory-read reply copies the complete requested range into one fixed 1,024-byte…", path: "tarwin/decisions/ob/ob-029-a-gdb-m-memory-read-reply-copies-the-7b50f7ec")
enum DecisionOB029AGdbMMemoryReadReply7B50F7EC {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        A GDB `m` memory-read reply copies the complete requested range into one fixed 1,024-byte inline snapshot before emitting `$`, then frames only that snapshot. Accessor failure during the copy produces a complete `E01` reply; no memory byte is reread after framing begins.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 28.5 requires debugger memory access through the stopped-machine composition but does not define unstable translation/accessor behavior. Validation followed by a second read can fail after the packet header has been emitted, producing a torn frame, or can observe different bytes across the range even though every CPU is stopped. Copy-then-send preserves all-or-nothing framing and one coherent evidence snapshot with fixed bounded kernel stack storage; the existing 1,024-byte command limit bounds the copy.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 419, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
