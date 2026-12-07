import DocKit

/// DocKit conversion of `MM-209` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "MM-209 — A page's frame is named to the tables as a position in the object space's frame memory…", path: "tarwin/decisions/mm/mm-209-a-page-s-frame-is-named-to-the-4fdd5af4")
enum DecisionMM209APageSFrameIsNamed4FDD5AF4 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        A page's frame is named to the tables as a position in the object space's frame memory plus a base the composition supplies (`frameBase`), or as the physical address a file page's lease carries. A page with no frame at publication time (reclaimed between resolution and publication) publishes nothing and the fault resumes, to be taken again.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        `TarwinMM` depends on `kcore` alone (MM-194) and its object space indexes frames from zero over memory it is given; only the composition knows where that memory is. Faulting again is correct and costs one trap; publishing a stale frame would not be.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1718, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
