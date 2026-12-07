import DocKit

/// DocKit conversion of `OB-079` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "OB-079 — While a breakpoint is set, the debugger's memory reads show the kernel's own bytes and…", path: "tarwin/decisions/ob/ob-079-while-a-breakpoint-is-set-the-debugger-s-75e0b1b5")
enum DecisionOB079WhileABreakpointIsSetThe75E0B1B5 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        While a breakpoint is set, the debugger's memory reads show the kernel's own bytes and its memory writes under a breakpoint change the saved bytes, not the break instruction (`readByte`, `writeByte`).
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        A debugger that read its own break instructions would disassemble them as kernel code, and a write that removed one would silently disarm the breakpoint; GDB's and LLDB's stubs behave this way.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 469, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
