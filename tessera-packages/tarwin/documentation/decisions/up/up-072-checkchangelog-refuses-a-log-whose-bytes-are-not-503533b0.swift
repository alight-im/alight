import DocKit

/// DocKit conversion of `UP-072` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "UP-072 — checkChangeLog refuses a log whose bytes are not text: a control byte other than the…", path: "tarwin/decisions/up/up-072-checkchangelog-refuses-a-log-whose-bytes-are-not-503533b0")
enum DecisionUP072CheckchangelogRefusesALogWhoseBytes503533B0 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `checkChangeLog` refuses a log whose bytes are not text: a control byte other than the tab and the carriage return of a line ending, or the delete byte, anywhere in the record refuses it as `nonTextBytes` at the byte's line before the line's structure is read. The tab is text; bytes at or above 0x80 are the non-ASCII text repertoire and are not interpreted because the log's structure is ASCII. `changeLogTrainWindow` and `newestChangeLogTrain` continue to derive train windows only after this conformance decision.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §33.6 makes the log the train sequence and UP-038 signs a manifest only with a conforming one, but the structural check once read headings only: damage inside a paragraph, including zero bytes the record itself carried on main between sequences 3010 and 3604, could conform and sign a train. Exact non-text refusal is damage evidence rather than a guess at which entry or heading the bytes belong to. Test: `ChangeLogTests.bytesThatAreNotTextRefuseTheLogWhereverTheyStand`.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 75, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
