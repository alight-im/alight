import DocKit

/// DocKit conversion of `PR-033` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PR-033 — Each hook family has one typed context constructor that fills the PR-011 lanes and…", path: "tarwin/decisions/pr/pr-033-each-hook-family-has-one-typed-context-constructor-5b9bcfbc")
enum DecisionPR033EachHookFamilyHasOneTyped5B9BCFBC {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Each hook family has one typed context constructor that fills the PR-011 lanes and zeroes the rest; tracepoint and function contexts refuse more words than their lanes hold. Scheduler events are context switch, wake-up and migration; block and file events are request and completion; packet direction is ingress or egress; audit events are handle creation, entitlement check and process creation.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 27.3 names the contexts and hook points; one constructor per family keeps every calling package from choosing its own lane order, and zeroed lanes keep a probe from reading a previous hit's words.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 366, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
