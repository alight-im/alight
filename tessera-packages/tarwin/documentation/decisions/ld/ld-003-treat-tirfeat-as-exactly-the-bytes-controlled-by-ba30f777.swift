import DocKit

/// DocKit conversion of `LD-003` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "LD-003 — Treat .tirfeat as exactly the bytes controlled by the feature table: the table count…", path: "tarwin/decisions/ld/ld-003-treat-tirfeat-as-exactly-the-bytes-controlled-by-ba30f777")
enum DecisionLD003TreatTirfeatAsExactlyTheBytesBA30F777 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Treat `.tirfeat` as exactly the bytes controlled by the feature table: the table count equals the section byte count, and the nth record names the nth byte in section order.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 7.3 requires exactly one record per byte in `.tirfeat` byte order and permits an empty table only when no feature bytes remain; sparse or extra records leave mutable bytes outside validation.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 526, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
