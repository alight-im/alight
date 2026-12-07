import DocKit

/// DocKit conversion of `LD-011` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "LD-011 — Fill feature bytes by querying a trusted CPU provider with each exact record name…", path: "tarwin/decisions/ld/ld-011-fill-feature-bytes-by-querying-a-trusted-cpu-fee21549")
enum DecisionLD011FillFeatureBytesByQueryingAFEE21549 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Fill feature bytes by querying a trusted CPU provider with each exact record name, snapshotting its result before writing any byte. Unknown names or unavailable encodings fail; the provider must derive every value from CPU state and the applicable TVISA rules.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 7.3 requires CPU-derived values, while the feature encodings reside in TVISA. Separating the authoritative provider from atomic installation avoids inventing those encodings or treating image-supplied values as CPU evidence.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 534, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
