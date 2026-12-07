import DocKit

/// DocKit conversion of `AA-015` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AA-015 — aarch64 watchdog and profiling pseudo-NMIs use GIC priority bytes 0x10 and 0x20…", path: "tarwin/decisions/aa/aa-015-aarch64-watchdog-and-profiling-pseudo-nmis-use-gic-06dc14e9")
enum DecisionAA015Aarch64WatchdogAndProfilingPseudoNmis06DC14E9 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        aarch64 watchdog and profiling pseudo-NMIs use GIC priority bytes 0x10 and 0x20, ordinary interrupts use 0xa0, masking ordinary interrupts uses ICC_PMR 0x30, and the interrupts-on mask is the maximum canonical value for the CPU interface's implemented priority width. Priority bytes with nonzero unimplemented low bits are rejected.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 18.1 requires pseudo-NMI watchdog and profiling delivery but does not assign GIC priority values. These values remain distinct and canonical even in the minimum four-bit priority space, preserve watchdog precedence over profiling, and use the architectural rule that priorities numerically greater than ICC_PMR are masked. This is priority masking rather than a false claim of a truly unmaskable interrupt.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1474, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
