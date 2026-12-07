import DocKit

/// DocKit conversion of `OB-002` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "OB-002 — Build debug transport inspection separately, with neither dependency nor entry point in…", path: "tarwin/decisions/ob/ob-002-build-debug-transport-inspection-separately-with-neither-70888bf1")
enum DecisionOB002BuildDebugTransportInspectionSeparatelyWith70888BF1 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Build debug transport inspection separately, with neither dependency nor entry point in release trace code.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        A boot option must not enable a release-image debugger.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 392, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
