import DocKit

/// DocKit conversion of `LT-003` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "LT-003 — The Object.info topic word is the §9.2 object-type number of the object the record…", path: "tarwin/decisions/lt/lt-003-the-object-info-topic-word-is-the-9-740570c9")
enum DecisionLT003TheObjectInfoTopicWordIs740570C9 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The `Object.info` topic word is the §9.2 object-type number of the object the record describes (Memory, Thread, Process, Job, Node, File, Endpoint, Stream).
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        LibTessera names topics by object ("topic Memory") and gives no numbers; the type number is already a stable part of the interface and needs no second table. Per EX-008 the owning object implementation produces the record.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2175, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
