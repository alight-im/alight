import DocKit

/// DocKit conversion of `PW-058` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PW-058 — Idle residency is recorded per CPU and state (IdleResidencyBook): completed stays and their Boot-clock time.", path: "tarwin/decisions/pw/pw-058-idle-residency-is-recorded-per-cpu-and-state-858da821")
enum DecisionPW058IdleResidencyIsRecordedPerCpu858DA821 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Idle residency is recorded per CPU and state (`IdleResidencyBook`): completed stays and their Boot-clock time. Only the CPU itself writes its row; any CPU may read, and each counter is exact though a read is not one instant across counters. A stay whose end is before its start on the clock counts as a stay of no time.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §26.5 has the power service report energy use and §34.2 compares idle power with Linux; without per-state residency a drain result cannot be explained. Atomic single-writer counters keep the idle path free of locks and independent of the number of CPUs.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1842, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
