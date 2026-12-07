import DocKit

/// DocKit conversion of `LT-015` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "LT-015 — The control block's shadow-stack base (offset 40) is zero when the thread starts.", path: "tarwin/decisions/lt/lt-015-the-control-block-s-shadow-stack-base-offset-2820023f")
enum DecisionLT015TheControlBlockSShadowStack2820023F {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The control block's shadow-stack base (offset 40) is zero when the thread starts.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        The kernel allocates the shadow stack inside `Thread.create` and returns only the handle (EX-122), so the creator cannot know the address; the thread's entry code records it from its own shadow-stack pointer.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2187, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
