import DocKit

/// DocKit conversion of `OB-032` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "OB-032 — Each kernel trace class has one payload definition, KernelEvent, over the ring record's…", path: "tarwin/decisions/ob/ob-032-each-kernel-trace-class-has-one-payload-definition-7abb7ce5")
enum DecisionOB032EachKernelTraceClassHasOne7ABB7CE5 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Each kernel trace class has one payload definition, `KernelEvent`, over the ring record's subject and value words: context switch (next thread, previous thread), wake-up (thread, waker or zero), interrupt (number, entry/exit), system call (thread; phase, 24-bit call number and 32-bit exit status), page fault (thread; page address with access and user-mode bits in the page-offset bits), block I/O (device; request/completion, operation and 48-bit request identifier), network I/O (interface; direction, transport protocol and 48-bit byte count), fence signal (fence, status) and power state change (domain or zero for the system; previous and new state). A field that does not fit is refused, and a record no emitter can produce decodes to no event. The 32-byte record and its version are unchanged.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 28.2 lists the event classes but not their contents. With one definition the emitting packages and the trace service cannot disagree on what a word means, and strict decoding keeps a corrupt slot from being exported as a plausible event.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 422, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
