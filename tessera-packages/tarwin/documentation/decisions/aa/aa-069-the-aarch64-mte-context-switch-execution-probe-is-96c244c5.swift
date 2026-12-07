import DocKit

/// DocKit conversion of `AA-069` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AA-069 — The aarch64 MTE context-switch execution probe is tarwin-arch-aarch64/tests/MTEProbe.", path: "tarwin/decisions/aa/aa-069-the-aarch64-mte-context-switch-execution-probe-is-96c244c5")
enum DecisionAA069TheAarch64MteContextSwitchExecution96C244C5 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The aarch64 MTE context-switch execution probe is `tarwin-arch-aarch64/tests/MTEProbe`. It starts QEMU's `virt,mte=on` machine at EL2, keeps the MMU and tag checking off, enables allocation-tag access through SCTLR_EL2.ATA and HCR_EL2.ATA, and programs TFSRE0_EL1 and TFSR_EL2 directly as asynchronous-fault evidence. With per-CPU MTE control bit 1 installed, two real `tarwin_aarch64_context_switch` round trips must leave the outgoing context's snapshot as TFSRE0 bits in the low byte plus TFSR bits shifted by eight and consume both live registers. A CPU without FEAT_MTE2 reports the probe as not run.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 5 requires optional hardware security features to be used when present, section 8 requires the context switch to carry execution state exactly, and the context implementation defines asynchronous tag-fault delivery as thread state. A tag-fault bit left live across a thread switch could be delivered to or consumed by the wrong thread, while one not consumed before the switch could be reported twice. QEMU cannot inject the architectural fault asynchronously on demand in this bare-metal composition, so the probe writes the same status registers the exception consumer reads and tests the observable synchronization contract rather than pretending the injection itself is policy.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2724, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
