import DocKit

/// DocKit conversion of `EX-172` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "EX-172 — Debug.isAttached and Debug.break (TarwinCall.debugIsAttached, TarwinCall.debugBreak…", path: "tarwin/decisions/ex/ex-172-debug-isattached-and-debug-break-tarwincall-857fa907")
enum DecisionEX172DebugIsattachedAndDebugBreakTarwincall857FA907 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `Debug.isAttached` and `Debug.break` (`TarwinCall.debugIsAttached`, `TarwinCall.debugBreak`, LibTessera 20.2) run over the native call context: `KernelTaskContext` conforms to `DebugCallContext` over a `DebugBreakMachine` (`providers/Sources/TarwinCallKernel/DebugBreak.swift`). LibTessera says "an attached debugger" without saying what one is on Tarwin; here a debugger is attached when the calling thread's exception lane or its process's has a handler (section 11.4 rule 1), the two lanes that see a breakpoint before anything outside the process. A job's handler and the system crash handler are not debuggers of the process. The check takes no reference (`KernelExceptionSpace.isBound`): one load when no lane is bound in the kernel, else two hashed lookups.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 11.4 has no debugger object; whoever holds a process's or a thread's exception channel is what stops and resumes it. Counting job lanes or the crash handler would make every process "debugged" on a system with a crash handler.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 962, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
