import DocKit

/// DocKit conversion of `EX-184` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "EX-184 — A call that names a Presence fails NotMainProcess in any process whose identity is not…", path: "tarwin/decisions/ex/ex-184-a-call-that-names-a-presence-fails-notmainprocess-030dc5ca")
enum DecisionEX184ACallThatNamesAPresence030DC5CA {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        A call that names a Presence fails `NotMainProcess` in any process whose identity is not the application's main process, before the handle is looked at.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        LibTessera 14.1 gives the Presence to the main process only and 14.3 names `NotMainProcess` as the error; a Presence carries neither `Duplicate` nor `Transfer`, so no other process can hold one and the answer does not depend on what it passed.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 974, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
