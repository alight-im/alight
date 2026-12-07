import DocKit

/// DocKit conversion of `LT-007` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "LT-007 — Log.write cuts a message longer than the kernel's message limit instead of failing.", path: "tarwin/decisions/lt/lt-007-log-write-cuts-a-message-longer-than-the-c6226d9e")
enum DecisionLT007LogWriteCutsAMessageLongerC6226D9E {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `Log.write` cuts a message longer than the kernel's message limit instead of failing.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        A log call that fails on a long message loses the diagnostic at the moment it matters; the kernel bounds are still honoured.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2179, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
