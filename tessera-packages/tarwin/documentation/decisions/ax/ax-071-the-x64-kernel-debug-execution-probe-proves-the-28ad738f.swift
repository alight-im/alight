import DocKit

/// DocKit conversion of `AX-071` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AX-071 — The x64 kernel-debug execution probe proves the architecture register boundary, not…", path: "tarwin/decisions/ax/ax-071-the-x64-kernel-debug-execution-probe-proves-the-28ad738f")
enum DecisionAX071TheX64KernelDebugExecutionProbe28AD738F {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The x64 kernel-debug execution probe proves the architecture register boundary, not debugger packet policy: it round-trips DR0 through DR3 through the production indexed accessors, requires out-of-range accesses to be inert, and uses one execution breakpoint plus one aligned eight-byte write watchpoint. The probe's handler records DR6/DR7 for each real #DB event, disables only the slot that reported, clears DR6 between events and resumes the execution-breakpoint target once.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 28.5 requires kernel debugging but does not define how the x64 architecture port's hardware evidence is separated from the GDB-stub composition. DR6 status is sticky and both execution and data events share #DB, so a probe that only observed a trap could not prove independent slot control or correct fault/trap resumption. Packet framing, stopping every CPU and release-image exclusion are composition responsibilities already outside the register primitive. Test evidence: `tarwin-arch-x64/tests/KernelDebugProbe/run.sh` passes on QEMU/KVM.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2866, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
