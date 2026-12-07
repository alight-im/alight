import DocKit

/// DocKit conversion of `FZ-017` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "FZ-017 — The engine keeps a counterexample past its cap of sixteen when it shows a failure no…", path: "tarwin/decisions/fz/fz-017-the-engine-keeps-a-counterexample-past-its-cap-f3f374ae")
enum DecisionFZ017TheEngineKeepsACounterexamplePastF3F374AE {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The engine keeps a counterexample past its cap of sixteen when it shows a failure no earlier input showed.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        A target with several defects, one of them common, filled the cap with the common one, and the rarer failures were reported with nothing to replay. The retained set stays bounded by the cap plus the target's failure vocabulary.
        """#)

        DocText("Evidence references").docHeading(1).tocID("evidence-references-1")

        DocMarkdown(#"""
        `conformance/fuzz/Sources/FuzzCore/Engine.swift`
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2419, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.

        The markdown row has more populated cells than the headed Decision and Reason columns; additional cells are preserved under descriptive headings rather than being compressed away.
        """#)
    }
}
