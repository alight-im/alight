import DocKit

/// DocKit conversion of `AA-028` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AA-028 — Kernel-mode aarch64 execution sets PSTATE.SSBS in the boot, secondary and…", path: "tarwin/decisions/aa/aa-028-kernel-mode-aarch64-execution-sets-pstate-ssbs-in-38200b8e")
enum DecisionAA028KernelModeAarch64ExecutionSetsPstate38200B8E {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Kernel-mode aarch64 execution sets PSTATE.SSBS in the boot, secondary and exception-entry shims before their first kernel memory access. Exception return restores the interrupted user value from SPSR; there is no separate user-policy decision in the architecture shim.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        TVISA aarch64.base makes FEAT_SSBS mandatory and section 25.8 requires architectural speculative-execution mitigations at the user-to-kernel boundary, but neither says who owns the bit. Hardware does not force SSBS on exception entry, so without an explicit transition the kernel would inherit user-controlled speculative store-bypass state. Setting it only for kernel execution preserves the user value exactly while closing that inheritance window.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1488, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
