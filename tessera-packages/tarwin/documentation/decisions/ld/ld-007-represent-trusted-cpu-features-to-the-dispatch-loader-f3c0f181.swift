import DocKit

/// DocKit conversion of `LD-007` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "LD-007 — Represent trusted CPU features to the dispatch loader in the existing wire feature-set encoding.", path: "tarwin/decisions/ld/ld-007-represent-trusted-cpu-features-to-the-dispatch-loader-f3c0f181")
enum DecisionLD007RepresentTrustedCpuFeaturesToTheF3C0F181 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Represent trusted CPU features to the dispatch loader in the existing wire feature-set encoding. Dispatch selects the first candidate whose feature names are all present. x64/rv64 store the rebased entry; AArch64 signs each slot and referencing v2 field separately with a caller-supplied process-key signer and the storage modifier from TVISA section 17.4. Stage all AArch64 signatures before writing.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 7.3 requires trusted CPU features and exactly one selection but does not define the loader-facing representation; reusing the wire encoding avoids a second feature namespace. Staging prevents a partially selected dispatch state after malformed input, address overflow or signing failure.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 530, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
