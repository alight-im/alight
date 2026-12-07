import DocKit

/// DocKit conversion of `TS-086` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "TS-086 — The portable scheduler owns @KernelFloatingPoint nesting and preemption deferral.", path: "tarwin/decisions/ts/ts-086-the-portable-scheduler-owns-kernelfloatingpoint-nesting-da43ac83")
enum DecisionTS086ThePortableSchedulerOwnsKernelfloatingpointNestingDA43AC83 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The portable scheduler owns `@KernelFloatingPoint` nesting and preemption deferral. Each CPU lane has at most eight active frames, a fixed implementation bound covering nested kernel uses plus bounded interrupt levels. Entry claims the zero-based frame before the architecture's interrupt-excluded copy; exit releases it only after the restore, so an interrupting bracket always uses a distinct frame and strict LIFO order preserves interrupted kernel state. While depth is nonzero, wake- and timer-driven dispatch is deferred before EEVDF selection changes accounting ownership, and the outermost exit first restores depth-zero user state and then rescans. Operations that themselves block, retire or donate a thread fail closed inside the bracket rather than switching with kernel registers live.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 12.10 requires the bracket to be safe under nesting and interrupted kernel execution and requires user state restoration before user execution, but does not choose a nesting representation or preemption boundary. One save frame cannot represent both the outer user state and kernel state interrupted at another nesting level; fixed per-CPU LIFO frames are the smallest exact representation. Deferring selection rather than switching inside the bracket prevents kernel registers from entering an eagerly saved user frame, while deferring before selection preserves exact CPU accounting for the machine thread still executing. Eight is a bounded resource policy, not a semantic limit visible to correct callers: exhaustive depth is reported and floating-point execution is forbidden.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1447, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
