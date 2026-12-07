import DocKit

/// DocKit conversion of `ST-029` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "ST-029 — In A.5, a successful reply's produced byte count means output bytes for…", path: "tarwin/decisions/st/st-029-in-a-5-a-successful-reply-s-produced-f8286895")
enum DecisionST029InA5ASuccessfulReplyF8286895 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        In A.5, a successful reply's produced byte count means output bytes for output-producing operations and consumed input bytes for `write`; other successful operations produce zero. A write count is bounded by its input share rather than its absent output share. Because error replies still have count zero, a server that fails after consuming input must either finish the request or report the consumed prefix as a short successful write; it must not silently report full length.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Appendix A.5 names `write` and positional File I/O permits short transfers, but the original ring state machine only bounded `produced` by the output share. Writes have no output share, so every nonzero consumed count would otherwise be a protocol fault and short writes could not exist. Binding the count to the direction of the transferred data preserves exact byte accounting without weakening the rule that errors expose no data.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1387, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
