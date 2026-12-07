import DocKit

/// DocKit conversion of `PW-061` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PW-061 — The tables follow the kernel's CPU order, given as the reg of each CPU the kernel runs…", path: "tarwin/decisions/pw/pw-061-the-tables-follow-the-kernel-s-cpu-order-6aebd7bc")
enum DecisionPW061TheTablesFollowTheKernelS6AEBD7BC {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The tables follow the kernel's CPU order, given as the `reg` of each CPU the kernel runs (what `treeProcessors` reports). Enabled CPU nodes the kernel does not run are passed over; a CPU the kernel runs that has no enabled node, or nodes in another order than the kernel's, refuse the read. CPUs whose handles give the same states share one slice of the table, found by comparing against the distinct tables already written.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        The kernel numbers CPUs in the tree's order of enabled nodes (tarwin-boot), so reading in that order costs one comparison per CPU and no search, whatever the number of CPUs; a different order would mean the two readers disagree about the machine. Sharing slices keeps the table the size of the distinct clusters, not of the CPU count.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1845, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
