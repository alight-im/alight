import DocKit

/// DocKit conversion of `OB-047` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "OB-047 — The panic record's two tails are read from the live rings of the stopped machine, newest record last.", path: "tarwin/decisions/ob/ob-047-the-panic-record-s-two-tails-are-read-6c099a47")
enum DecisionOB047ThePanicRecordSTwoTails6C099A47 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The panic record's two tails are read from the live rings of the stopped machine, newest record last. The log tail is the whole 288-byte records the log ring still holds, oldest first (`KernelLog.tailBytes`, `tailByte`). The trace tail (`KernelTraceRings.tail`) is 36-byte items, each a little-endian 32-bit CPU followed by one 32-byte trace record, in rows of one item per CPU in CPU order: the last row is every CPU's newest record, the row before it every CPU's second newest, and a CPU with no record that old has an all-zero record there. Both tails include records the services already took. A reader counts and reads items from the end of a tail (`panicTraceTailItem`, `panicLogTailEntry`), because a tail cut to fit the record loses bytes at its front.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 28.4 puts the log tail and the trace tail in the panic record but defines neither, and a trace record does not name its CPU. `capturePanic` keeps the last bytes of each tail when the record is too small, so the order decides what survives: rows across CPUs keep the same number of newest records for every CPU, where ring-after-ring order would keep one CPU's history and lose the others'. Arithmetic addressing means the panic path neither allocates nor merges.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 437, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
