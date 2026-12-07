import DocKit

/// DocKit conversion of `AA-079` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AA-079 — Kernel stack and exception-topology validators take the selected stage-one descriptor…", path: "tarwin/decisions/aa/aa-079-kernel-stack-and-exception-topology-validators-take-the-cba680e1")
enum DecisionAA079KernelStackAndExceptionTopologyValidatorsCBA680E1 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Kernel stack and exception-topology validators take the selected stage-one descriptor format from the kernel translation being proved: membership in Tarwin's kernel range is measured from `armKernelHalfBase` and backing frames from `ArmDescriptorFormat.physicalLimit`, rather than from the 48-bit constants. This applies to thread data/shadow stacks, per-CPU exception control blocks and stacks, stop stacks, guarded-control-stack proofs and the finished-root local-write probe. Translation-table backing remains below 2^48 in both formats (AA-059); only mapped stack, control and device-visible frames may use FEAT_LPA2's wider output addresses. Unchecked guarded-control-stack construction names its format explicitly, and the old undifferentiated `upperHalfBase` constants are removed in favor of `armKernelHalfBase`.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin.md section 13.1 makes FEAT_LPA2's 52-bit output addresses an architecture capability and section 8.3 makes the kernel's stacks architecture memory, but does not say whether pinned kernel backing must remain below 2^48. AA-059 already imposes that narrower bound on translation tables for a hardware-root reason; applying it to ordinary pinned frames would make much of LPA2 physical memory unusable for kernel stacks even when the descriptors encode it. The validators already receive the root whose regime they prove, so deriving both virtual and physical limits from it is the smallest exact boundary and preserves fail-closed behavior in the 48-bit regime. Host tests construct 52-bit roots with stack, control and stop-stack frames at or above 2^48 and prove acceptance there plus continued rejection of wrong-range arithmetic.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2867, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
