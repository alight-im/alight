import DocKit

/// DocKit conversion of `AR-075` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AR-075 — The rv64 kernel composition's generic archMaskInterrupts is Rv64OrdinaryInterruptMask…", path: "tarwin/decisions/ar/ar-075-the-rv64-kernel-composition-s-generic-archmaskinterrupts-60fa9e03")
enum DecisionAR075TheRv64KernelCompositionSGeneric60FA9E03 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The rv64 kernel composition's generic `archMaskInterrupts` is `Rv64OrdinaryInterruptMask`, not the raw sstatus mask. An ordinary critical section therefore admits exactly the pseudo-NMI band: the stop IPI through the IMSIC threshold and the local counter-overflow heartbeat through sie.LCOFIE. The raw hard mask remains for entry, halt and other paths that explicitly need every supervisor interrupt held. The ordinary mask token carries sstatus.SIE in bit 63 in addition to the IMSIC threshold and the timer/software sie bits; masking inside a raw hard mask returns a token that restores to hard-masked, satisfying `KernelInterruptMask`'s nesting contract instead of reopening the pseudo-NMI band early. Restore clears sstatus.SIE while the three independent registers move, then reinstates only the global state the token carried.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Sections 18.3 and 30.2 require stop and hard-lockup evidence to reach a CPU holding ordinary interrupts back, while kcore requires architecture masks to nest. Before this choice the rv64 composition used the raw mask, so no pseudo-NMI band existed in the running kernel; using the ordinary mask without carrying sstatus.SIE would have violated nesting instead. Keeping both bands explicit is the root fix: ordinary kernel exclusion is interrupt-band-relative exactly as x64 IF is NMI-relative, while the raw architecture primitive remains available where even that band is inadmissible. Host token tests cover the nested states and bounded formation cost; the two-hart IPI probe already exercises stop delivery inside the ordinary mask.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2872, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
