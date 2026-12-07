import DocKit

/// DocKit conversion of `SE-091` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "SE-091 — x64 supervisor shadow-stack activation has a canonical proof composition in…", path: "tarwin/decisions/se/se-091-x64-supervisor-shadow-stack-activation-has-a-canonical-8617dd8d")
enum DecisionSE091X64SupervisorShadowStackActivationHas8617DD8D {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        x64 supervisor shadow-stack activation has a canonical proof composition in `tarwin-security/ports/Sources/TarwinSecurityPorts/X64.swift`'s `X64SupervisorShadowStack`: construction requires machine-wide shadow-stack and indirect-branch-tracking evidence; `bootActivationOperands` proves the calling CPU, already masked interrupts, no live SSP, CR4.CET and IA32_S_CET exactly the kernel entry's preactivation forward-edge state before returning the validated final qword of the first-thread shadow extent and complete Tarwin supervisor CET value; and `activatedShadowStackMatches` proves exact Tarwin supervisor CET plus a live aligned SSP inside that extent. The port deliberately has no returning `install` wrapper around the architectural `tarwin_x64_activate_shadow_stack` entry point: activation rewrites only its direct caller's return edge, so such a wrapper could never safely return a result through frames that predate activation. A nonreturning boot-CPU frame composes token, primitive and postactivation proof directly; secondary CPUs activate in the architecture trampoline and can use the same postactivation proof during admission. The final qword is not `X64KernelThreadStack.initialShadowTokenAddress`, which belongs to a thread first entered through a later context switch.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin section 8.3 gives every kernel thread a shadow stack and section 25.2 makes x64 backward-edge integrity mandatory, but the architecture primitive alone left the exact preactivation and postactivation obligations to every boot composition. Splitting the proofs rather than hiding activation behind a returning helper preserves the primitive's control-flow invariant while making the token shape, exact once precondition, control-word states and memory-extent proof canonical. Compile coverage: `ports/check-embedded.sh`; execution evidence for the underlying primitive remains `tarwin-arch-x64/Tests/ControlFlowProbe`.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 113, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
