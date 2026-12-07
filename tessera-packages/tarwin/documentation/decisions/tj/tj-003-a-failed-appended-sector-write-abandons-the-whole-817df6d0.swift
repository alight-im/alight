import DocKit

/// DocKit conversion of `TJ-003` from the Tessera implementation decision log.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "TJ-003 — A failed appended-sector write abandons the whole open transaction and rewinds its…", path: "tarwin/decisions/tj/tj-003-a-failed-appended-sector-write-abandons-the-whole-817df6d0")
enum DecisionTJ003AFailedAppendedSectorWriteAbandons817DF6D0 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        A failed appended-sector write abandons the whole open transaction and rewinds its in-memory tail, but does not fence the writer
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Publication failure must fence because the new anchor may exist. An append failure happens before the publication point: even if the write's failure answer was uncertain and the bytes reached media, no stable anchor can name them, so rewriting the same tail is safe. Continuing the original transaction could publish a hole or uncertain sector, while fencing would make a recoverable pre-publication media error require a needless remount
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `docs/decisions.md`, line 10, in the Tessera implementation decision log.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
