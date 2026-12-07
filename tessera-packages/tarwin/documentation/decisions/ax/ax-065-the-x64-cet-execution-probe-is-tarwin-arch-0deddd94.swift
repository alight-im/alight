import DocKit

/// DocKit conversion of `AX-065` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AX-065 — The x64 CET execution probe is tarwin-arch-x64/tests/ControlFlowProbe.", path: "tarwin/decisions/ax/ax-065-the-x64-cet-execution-probe-is-tarwin-arch-0deddd94")
enum DecisionAX065TheX64CetExecutionProbeIs0DEDDD94 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The x64 CET execution probe is `tarwin-arch-x64/tests/ControlFlowProbe`. It starts through the same PVH boot-contract harness as the kernel-entry probe, runs the real `tarwin_x64_kernel_entry`, installs the real vector thunks, replaces the coarse boot map with 4 KiB leaves at the two fixed probe pages, marks them Write=0/Dirty=1, activates a supervisor shadow stack through the real `tarwin_x64_activate_shadow_stack`, and then checks an indirect jump without ENDBR64 as #CP/ENDBR, a valid ENDBR64 target, a forged ordinary-stack return address as #CP/NEAR-RET, refusal of an ordinary store to a shadow-stack page as a shadow-stack page fault, and a successful WRSS write/read. The runner uses KVM `host` where KVM exists and otherwise a TCG CPU description with `cet-ss` and `cet-ibt`; absence of either CPU feature prints NOT RUN rather than a pass.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 5.1 makes supervisor CET mandatory and section 8 requires context and exception state to survive exactly, while rv64 already has execution evidence for the corresponding Zicfiss/Zicfilp paths. A bare-metal probe is needed because Linux or another host OS owns CET controls and cannot delegate them. KVM on CET hardware is valid execution evidence; QEMU 6.2 has no x64 CET emulation and the development processor enumerates neither feature, so this change verifies compilation, boot, CPUID absence reporting and harness exit but intentionally claims no positive CET execution. The context-switch token handoff and user-mode hand-over remain further probe work rather than being asserted here.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2731, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
