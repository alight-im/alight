import DocKit

/// DocKit conversion of `GP-041` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "GP-041 — The Ember client gives each presentation queue one shared event; every submitted frame…", path: "tarwin/decisions/gp/gp-041-the-ember-client-gives-each-presentation-queue-one-8a006ccc")
enum DecisionGP041TheEmberClientGivesEachPresentation8A006CCC {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The Ember client gives each presentation queue one shared event; every submitted frame reserves the next point, which is reached only by that frame's `rendered` receipt or by its failure. A failed point advances the value and is recorded as failed. A completion that does not match the frame in flight, in serial or in phase order, loses the queue; a lost queue keeps its outstanding frame and source texture until the caller supplies drain evidence.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Ember.md sections 11, 12 and 21 require advance only on exact completion, no indeterminate waiter and drain before reuse, but do not define the client-side point assignment or what a client does with an out-of-order completion.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2354, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
