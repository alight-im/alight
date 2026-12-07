import DocKit

/// DocKit conversion of `LT-045` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "LT-045 — Debug.isAttached and Debug.break are tested on the same kernel task context through…", path: "tarwin/decisions/lt/lt-045-debug-isattached-and-debug-break-are-tested-on-7f7b9758")
enum DecisionLT045DebugIsattachedAndDebugBreakAre7F7B9758 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `Debug.isAttached` and `Debug.break` are tested on the same kernel task context through `DebugCalls` (`TaskServicesKernelTests.swift`). The test binds the exception lanes directly on the kernel's exception space, since no call of section 31 binds one, and stands in for the entry path (the caller's saved address, registers and backtrace) and for the debugger behind the channel. As no thread sleeps in the test kernel, the debugger's answer (resume, terminate, unhandled, leaving, or no room for the message) is given while the message is offered to it. What is checked is the kernel's: a debugger is the handler of the thread's lane or of its process's and nothing else, a break is a breakpoint with the caller's state offered to the thread's handler then the process's, it never reaches a job's handler, the crash reporter or the crash record, and a debugger that terminates the thread ends that thread only.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        LibTessera 20.2 defines the two calls and section 11.4 the lanes, but neither says how a debugger attaches; binding a lane is the only kernel operation that makes one, so the test uses it as the part of the kernel that sets an exception channel would. Answering during the offer is the one order a kernel without sleeping threads can follow, and it goes through the same exchange (`answer`, `handlerClosed`) a real handler uses.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2217, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
