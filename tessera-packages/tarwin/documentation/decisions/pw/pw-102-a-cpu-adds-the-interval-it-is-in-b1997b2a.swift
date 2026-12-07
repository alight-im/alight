import DocKit

/// DocKit conversion of `PW-102` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PW-102 — A CPU adds the interval it is in at its next boundary: a switch, a frequency change, or…", path: "tarwin/decisions/pw/pw-102-a-cpu-adds-the-interval-it-is-in-b1997b2a")
enum DecisionPW102ACpuAddsTheIntervalItB1997B2A {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        A CPU adds the interval it is in at its next boundary: a switch, a frequency change, or `settle`, called from the scheduler tick of a running CPU. A sample of a ledger over a run book holds what each CPU added up to its last boundary and does not extrapolate the interval in flight; once the process has left the CPUs the sample is exact to the femtojoule.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Reading another CPU's open interval needs either a lock on its slot or a consistent multi-word read of it, both of which put cost back on the switch. Battery usage reporting is read at intervals far longer than a tick, and the final summary of a process, taken after its threads left the CPUs, lacks nothing.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1886, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
