import DocKit

/// DocKit conversion of `AX-040` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AX-040 — The x64 TARWIN-K0002 stack-depth check is the hosted tool tarwin-stack-depth-x64, run…", path: "tarwin/decisions/ax/ax-040-the-x64-tarwin-k0002-stack-depth-check-is-5ee24c36")
enum DecisionAX040TheX64TarwinK0002StackDepth5EE24C36 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The x64 TARWIN-K0002 stack-depth check is the hosted tool tarwin-stack-depth-x64, run on the linked image, with the same analysis, edges, label joining and annotation file as AR-043 and a budget of 80% of 24576 bytes.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 8.3 requires the build to fail on a call path over 80% of the stack and names no mechanism on x64. The tool decodes x86-64 instruction lengths in 64-bit mode (legacy prefixes, REX, VEX, EVEX, the one-byte, 0F, 0F38 and 0F3A maps); bytes it cannot decode are refused, never skipped. Every function is charged the 8-byte return address its caller pushed. Frames come from push, pop, `add`/`sub rsp, imm`, `lea rsp, [rsp+d]` and `and rsp, -2^k` (charged the worst alignment loss); `mov rbp, rsp` records the frame pointer and `leave`, `mov rsp, rbp` and `lea rsp, [rbp+d]` restore through it; any other write to RSP needs a `frame` annotation. `call rel32` is a call, `jmp`/`jcc` leaving the function are edges, indirect calls and jumps need `calls`. x86 has no mapping symbols, so Entry.S types its symbols (`@function`, `@object` for the trampoline data header) and the real-mode and protected-mode trampoline code is annotated `foreign`. The common exception entry is charged 1624 bytes: a nested entry's CPU-pushed frame and alignment, the stub's words, the five saved registers, the trap frame allocation and its 64-byte alignment. A direct call to a label inside the calling function is not an activation of that function: it makes no call edge, and the function's frame, which then includes return addresses the scan cannot count, must be stated with `frame` (the same rule in the rv64 tool, AR-043).
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1728, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
