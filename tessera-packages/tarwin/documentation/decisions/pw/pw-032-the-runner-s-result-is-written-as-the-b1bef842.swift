import DocKit

/// DocKit conversion of `PW-032` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PW-032 — The runner's result is written as the counter record the acceptance collection reads at…", path: "tarwin/decisions/pw/pw-032-the-runner-s-result-is-written-as-the-b1bef842")
enum DecisionPW032TheRunnerSResultIsWrittenB1BEF842 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The runner's result is written as the counter record the acceptance collection reads at the head of the `power.10000-cycles` capture: a header line with the record name, format version and release, then `collection` (the collection UUID in upper-case 8-4-4-4-12 form), `key`, `arch`, `build`, `successful-cycles` and `failed-cycles`, one tab-separated pair per line, then a terminator line. Release, architecture and build are supplied by the caller; a field that is empty or holds anything but printable ASCII, or a buffer too small for the whole record, yields no record.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        The acceptance collection already defines this record and nothing emitted it. Emitting it from the code that counted the cycles keeps the evidence from being transcribed by hand; refusing control characters keeps a caller-supplied field from forging a line, and refusing truncation keeps a partial record from being read as a complete one.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1816, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
