import DocKit

/// DocKit conversion of `OB-027` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "OB-027 — A kernel-debugger session has explicit disconnected, stopped and running states.", path: "tarwin/decisions/ob/ob-027-a-kernel-debugger-session-has-explicit-disconnected-10cc9272")
enum DecisionOB027AKernelDebuggerSessionHasExplicit10CC9272 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        A kernel-debugger session has explicit disconnected, stopped and running states. A successful continue or step moves the session to running; while running, register, memory, breakpoint and execution-control packets receive an empty reply without machine access, detach remains valid, and only the composition's synchronous all-CPU stop event emits the `$S05` stop reply and returns the session to stopped. Connection close in either active state performs exactly one closeout resume, which the composition makes harmless for CPUs already running.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 28.5 requires all CPUs to be stopped for kernel debugging but the GDB protocol necessarily resumes them for continue and step. Without an explicit running state, a client packet racing that execution could read or mutate registers, memory or breakpoints as if the CPUs were still frozen, and detach during the race could leave a machine halted after the debugger disappeared. The state machine makes machine access evidence-based while preserving the protocol's detach and asynchronous stop-reply behavior.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 417, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
