import DocKit

/// DocKit conversion of `RC-002` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "RC-002 — Free-memory watermarks scale with the machine: critical at one 256th of total pages…", path: "tarwin/decisions/rc/rc-002-free-memory-watermarks-scale-with-the-machine-critical-e8e1f9fd")
enum DecisionRC002FreeMemoryWatermarksScaleWithTheE8E1F9FD {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Free-memory watermarks scale with the machine: critical at one 256th of total pages, warning twice that, target twice warning, with a floor of one page at critical so tiny machines stay ordered (`watermarksForMachine`). A reclamation pass owes the deficit from free memory up to the target, never merely to critical, so the allocation after a successful pass does not instantly re-enter pressure.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 13.10 requires the warning and critical levels and that reclamation "keep free memory above the critical threshold" but gives no sizes. A fixed fraction scales across device classes without a table, and the 1:2:4 ratios keep the signaling ahead of the exhaustion at every size.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2940, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
