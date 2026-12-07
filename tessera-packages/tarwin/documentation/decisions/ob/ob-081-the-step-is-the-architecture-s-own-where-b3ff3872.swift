import DocKit

/// DocKit conversion of `OB-081` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "OB-081 — The step is the architecture's own where there is one: the trap flag on x64 and the…", path: "tarwin/decisions/ob/ob-081-the-step-is-the-architecture-s-own-where-b3ff3872")
enum DecisionOB081TheStepIsTheArchitectureSB3FF3872 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The step is the architecture's own where there is one: the trap flag on x64 and the software-step state (`PSTATE.SS`, with `PSTATE.D` clear for the one instruction and put back after) on aarch64, both changes of the saved register set; the composition enables `MDSCR_EL1.SS` and `KDE` on the stepping processor. rv64 has no step in supervisor mode: the stub works out where the instruction goes next from the stopped registers (jumps, compressed jumps, conditional branches evaluated, register jumps) and puts a temporary break instruction there, or uses the debugger's breakpoint already there. A break instruction, `sret` and `mret` cannot be stepped and the step is refused.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        The hardware step needs no instruction decoding and is exact across exceptions. rv64's debug-mode step is a debug-module facility outside the kernel; computing the successor is what GDB's kernel stubs do there. A trap return leaves the stepped context, so no successor in it exists.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 471, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
