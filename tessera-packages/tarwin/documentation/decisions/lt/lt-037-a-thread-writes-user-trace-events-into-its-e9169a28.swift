import DocKit

/// DocKit conversion of `LT-037` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "LT-037 — A thread writes user trace events into its ring through ThreadTraceRing…", path: "tarwin/decisions/lt/lt-037-a-thread-writes-user-trace-events-into-its-e9169a28")
enum DecisionLT037AThreadWritesUserTraceEventsE9169A28 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        A thread writes user trace events into its ring through `ThreadTraceRing` (`libtessera/Sources/LibTesseraNative/TraceRing.swift`), which has the six `Trace` operations and never enters the kernel. The ring is the one `tarwin-trace` defines for a user thread (`UserTraceProducer`, `parseUserTraceRecord`): a power of two of 64 to 65,536 slots of one 256-byte record each, the count written published by the thread and the count read by the trace service; a count read that cannot be right gives no slot. A full ring drops the event and counts it. The event's time is `Monotonic` from the time page; when the page cannot answer after 64 tries the event is dropped and counted, never stamped by a system call. Whether a category is recorded is one bit of a shared bitmap (`TraceEnableMap`, a power of two of 8 to 16,384 bytes read as 64-bit words): the bit is the 64-bit FNV-1a hash of the category's name, its two halves exclusive-ored, reduced to the bitmap's size. `TraceCategory` computes the hash once where a category is declared, so a disabled category costs one load. Two categories may share a bit: the event of the other is written and the trace service, which reads the category name in every record, drops it. The ring, its two counts and the bitmap are handed to the writer as mapped memory; which call or startup field names them is open question 36 of `spec-audit.md`. The six trace system calls of the call table stay as the methods of `LibTessera` for a thread that has no ring.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 28.2 has user trace events written "into per-thread rings without system calls" and LibTessera section 20.1 has a disabled category cost "a shared-page bitmap check"; LibTessera had only the six calls, which enter the kernel for every event and for the enabled check. Categories are names, not numbers, so a bitmap needs a rule from name to bit that both sides compute alone: a fixed hash is that rule, and a shared bit costs a discarded record, never a wrong trace, because the record carries the name. A system call for the time would break the one property the sentence states. `TraceRingTests` holds the writer to the trace package's parser, encoder, shape rule and ring geometry; `libtessera-bench` measures a disabled and a written event at 64 and 65,536 slots.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2209, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
