import DocKit

/// DocKit conversion of `PN-007` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PN-007 — Other CPUs are stopped with a maskable stop interrupt, then any CPU that has not…", path: "tarwin/decisions/pn/pn-007-other-cpus-are-stopped-with-a-maskable-stop-4a22aa6a")
enum DecisionPN007OtherCpusAreStoppedWithA4A22AA6A {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Other CPUs are stopped with a maskable stop interrupt, then any CPU that has not published within the budget is sent an NMI or pseudo-NMI and given a second budget. The train's budget is 1 s per phase; each wait is also bounded by a poll count. A CPU that still has not stopped does not prevent the record or the reset.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §30.1 requires stopping other CPUs and then rebooting; a CPU stuck with interrupts masked is the usual cause of a lockup panic and needs the NMI. Bounding by iterations as well as by time keeps the path finite when the clock itself is what failed. Losing the whole record because one CPU is dead would discard the evidence.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2771, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
