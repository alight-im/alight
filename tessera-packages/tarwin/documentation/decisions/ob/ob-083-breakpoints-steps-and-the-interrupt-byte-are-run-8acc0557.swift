import DocKit

/// DocKit conversion of `OB-083` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "OB-083 — Breakpoints, steps and the interrupt byte are run on a target by the same…", path: "tarwin/decisions/ob/ob-083-breakpoints-steps-and-the-interrupt-byte-are-run-8acc0557")
enum DecisionOB083BreakpointsStepsAndTheInterruptByte8ACC0557 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Breakpoints, steps and the interrupt byte are run on a target by the same `trace.stop-all` case (OB-072 said continue and step were refused there; they no longer are). The processor that executes a break instruction stops the machine from its trap and is the stub's processor, on the same serial line, until the machine runs again; the first processor polls the line for the interrupt byte while the machine runs and holds itself (`DebugStopBoard.hold`, no interrupt) whenever another processor has stopped it. A break trap first stops the machine and only then asks the breakpoint table whose instruction it was: a trap that loses the stop to another processor is held with the registers it trapped with, its program counter at the instruction, and executes whatever is there when it leaves. With the machine its own, a trap whose address is no breakpoint resumes the machine, and is the debugger's only if memory no longer holds a break instruction there (the debugger took it back while the trap was in flight). A step of the stopping processor leaves its trap and comes back through the step trap into the stub; a step of another processor leaves and re-enters its hold. The first processor is not stepped.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        The table and the transport are single-owner state; the stop board is the only thing that says who owns them, so the trap takes the board before it reads either. On x64 the stop interrupt is not maskable and arrives inside another processor's break trap; that processor is held with its trap's registers, not the handler's, so the debugger sees it at the breakpoint.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 473, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
