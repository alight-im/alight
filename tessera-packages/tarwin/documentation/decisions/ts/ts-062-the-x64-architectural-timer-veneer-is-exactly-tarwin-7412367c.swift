import DocKit

/// DocKit conversion of `TS-062` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "TS-062 — The x64 architectural timer veneer is exactly tarwin_x64_tsc_ticks…", path: "tarwin/decisions/ts/ts-062-the-x64-architectural-timer-veneer-is-exactly-tarwin-7412367c")
enum DecisionTS062TheX64ArchitecturalTimerVeneerIs7412367C {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The x64 architectural timer veneer is exactly `tarwin_x64_tsc_ticks`, `tarwin_x64_tsc_deadline` and `tarwin_x64_tsc_disarm`. The counter read is `LFENCE; RDTSC; LFENCE`; deadline and disarm write IA32_TSC_DEADLINE (`0x6e0`), with zero disarming it.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 17.1 names the invariant TSC and section 17.2 TSC-deadline but not the machine veneer shared by the portable time package and the x64 architecture lane. An exact symbol contract keeps integration a linking exercise, while fencing the sample preserves the time page's ordering requirement without imposing those instructions on architectures whose counters have different ordering rules.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1219, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
