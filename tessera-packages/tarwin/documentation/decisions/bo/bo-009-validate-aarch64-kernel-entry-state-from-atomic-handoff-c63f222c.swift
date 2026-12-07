import DocKit

/// DocKit conversion of `BO-009` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "BO-009 — Validate AArch64 kernel-entry state from atomic handoff evidence: CurrentEL is EL2, EL2…", path: "tarwin/decisions/bo/bo-009-validate-aarch64-kernel-entry-state-from-atomic-handoff-c63f222c")
enum DecisionBO009ValidateAarch64KernelEntryStateFromC63F222C {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Validate AArch64 kernel-entry state from atomic handoff evidence: `CurrentEL` is EL2, EL2 stage-1 paging is off, IRQ and FIQ are masked, `x0` equals the aligned TBIB physical address, and cache-maintenance completion evidence covers every independently established loaded-image extent. Cache cleaning is operational evidence supplied by the boot path because it is not later-observable control state; other-CPU PSCI hold remains separate.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin §6.6 requires EL2, MMU off, clean data and instruction caches for loaded images, masked interrupts and the TBIB physical address in `x0`. Register and exception-level evidence cannot be reconstructed after entry, and cache maintenance cannot be proven from memory bytes, so validation requires explicit atomic and per-extent evidence rather than a global Boolean or nothing.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1016, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
