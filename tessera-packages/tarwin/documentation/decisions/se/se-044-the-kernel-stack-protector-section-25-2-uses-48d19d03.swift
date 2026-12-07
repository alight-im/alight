import DocKit

/// DocKit conversion of `SE-044` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "SE-044 — The kernel stack protector (section 25.2) uses one global guard, __stack_chk_guard, on…", path: "tarwin/decisions/se/se-044-the-kernel-stack-protector-section-25-2-uses-48d19d03")
enum DecisionSE044TheKernelStackProtectorSection2548D19D03 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The kernel stack protector (section 25.2) uses one global guard, `__stack_chk_guard`, on every architecture: 64 bits of boot entropy with the lowest-addressed byte forced to zero, redrawn when the remaining 56 bits are zero, installed once from the boot entry routine before another CPU starts and never changed. `__stack_chk_fail` calls the C entry `tarwin_stack_check_failed` (the panic package's memory-corruption panic) and never returns. The symbols are in `tarwin-security/stack-protector/StackProtectorRuntime.swift`, compiled only into the kernel. `check-stack-protector-embedded.sh` compiles a frame with a stack buffer under the kernel's flags (`KERNEL_SWIFT_FLAGS`) for the three targets and fails when it does not compare against the guard.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        The spec requires stack protectors without naming the guard's source, shape or failure path. A zero byte stops string overruns from copying the guard; a global guard is what the Embedded Swift toolchain emits for all three bare-metal targets, so no per-thread guard register is reserved. A hosted process already has these symbols from its C library, so they cannot live in the SwiftPM target.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1595, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
