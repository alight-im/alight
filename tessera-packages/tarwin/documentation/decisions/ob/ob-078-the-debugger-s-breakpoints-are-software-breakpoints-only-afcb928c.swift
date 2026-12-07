import DocKit

/// DocKit conversion of `OB-078` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "OB-078 — The debugger's breakpoints are software breakpoints only (Z0/z0): the stub replaces the…", path: "tarwin/decisions/ob/ob-078-the-debugger-s-breakpoints-are-software-breakpoints-only-afcb928c")
enum DecisionOB078TheDebuggerSBreakpointsAreSoftwareAFCB928C {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The debugger's breakpoints are software breakpoints only (`Z0`/`z0`): the stub replaces the instruction with the architecture's break instruction (aarch64 `brk #0`, kind 4; x64 `int3`, kind 1; rv64 `c.ebreak` for kind 2 and `ebreak` for kind 4) and keeps the replaced bytes in a table in memory the composition provides (`DebugBreakpointTable`, 1 to 65,536 breakpoints, 16 bytes each plus an open-addressing index). Setting the same breakpoint twice is one breakpoint; one that would share bytes with another, that the table has no room for, or whose memory does not keep the write is refused with memory as it was. Hardware breakpoints and watchpoints are answered as unsupported.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 28.5 requires the GDB remote protocol and names no breakpoint kinds. Software breakpoints are what LLDB uses for kernel text by default and need no per-processor debug-register state on three ISAs; a fixed table keeps the stub free of allocation (section 8.1), and the index keeps set, clear and the lookup at a trap independent of how many are set (measured at 65,536).
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 468, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
