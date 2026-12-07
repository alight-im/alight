import DocKit

/// DocKit conversion of `PW-101` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PW-101 — On a kernel with more than one CPU the dispatch path accounts run time in an…", path: "tarwin/decisions/pw/pw-101-on-a-kernel-with-more-than-one-cpu-26a76951")
enum DecisionPW101OnAKernelWithMoreThan26A76951 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        On a kernel with more than one CPU the dispatch path accounts run time in an `EnergyRunBook`, not through `EnergyLedger.switchCPU`: each CPU owns one cache-line slot (bound process, last boundary, rate), and adds run time, unmodelled time and energy to the process's cache-line cell with atomic additions. The ledger made with `init(id:accounts:runs:counters:)` moves a cell's content into the account when the account is sampled or closed; its own `switchCPU` then refuses. The serialized form stays for single-CPU compositions and doubles, and both give the same usage for the same history.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 26.5 has the kernel account run time per frequency, which happens at every context switch. One serialized book makes every switch on every CPU take the same lock; the scheduler is per-CPU precisely so that a switch shares nothing. With the run book a switch touches the CPU's own slot and the cells of the two processes involved, whatever the number of CPUs and accounts.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1885, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
