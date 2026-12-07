import DocKit

/// DocKit conversion of `IM-022` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "IM-022 — A captured processor's registers are the words of the architecture's trap frame…", path: "tarwin/decisions/im/im-022-a-captured-processor-s-registers-are-the-words-472be9da")
enum DecisionIM022ACapturedProcessorSRegistersAre472BE9DA {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        A captured processor's registers are the words of the architecture's trap frame: aarch64 x0 to x30, SP, ELR, SPSR, ESR, FAR (36 words); x64 `X64TrapLayout` from rax through cr2; rv64 `Rv64TrapLayout` from ra through stval. A panic raised by running code (no trap frame) records the callee-saved registers, stack pointer, return address and status as its caller has them, other words zero. The backtrace is a frame-pointer walk of at most 64 return addresses, confined to the kernel stack that holds the frame pointer; a frame pointer outside every kernel stack records the program counter alone.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 28.4 says "registers of every CPU, backtraces" without a layout. The trap frame is the layout the architecture packages already define and debuggers of the image can be given.
        """#)

        DocText("Rejected alternatives").docHeading(1).tocID("rejected-alternatives-1")

        DocMarkdown(#"""
        A separate register layout for the record (rejected: a second layout to keep in step with the trap frame).
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2265, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.

        The markdown row has more populated cells than the headed Decision and Reason columns; additional cells are preserved under descriptive headings rather than being compressed away.
        """#)
    }
}
