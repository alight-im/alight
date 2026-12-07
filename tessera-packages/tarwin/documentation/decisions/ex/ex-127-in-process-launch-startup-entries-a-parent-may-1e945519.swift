import DocKit

/// DocKit conversion of `EX-127` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "EX-127 — In Process.launch startup entries, a parent may supply only StdIn, StdOut, StdErr and…", path: "tarwin/decisions/ex/ex-127-in-process-launch-startup-entries-a-parent-may-1e945519")
enum DecisionEX127InProcessLaunchStartupEntriesA1E945519 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        In Process.launch startup entries, a parent may supply only StdIn, StdOut, StdErr and application tags from 4096 upward. System, Presence, container, bundle, entitlement, launch-info, parent-channel, job and executable tags are Launcher-minted and are rejected before any handle moves.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        LibTessera reserves tags the parent may not supply but does not enumerate that boundary. Those fixed objects either name launcher-owned authorities or are products of the launch itself; accepting parent handles for them would let the parent counterfeit container, entitlement, bundle, job or private-channel authority. The standard streams are the only fixed handles whose semantics are parent redirection, so this is the safest narrow boundary.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 917, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
