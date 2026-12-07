import DocKit

/// DocKit conversion of `EX-008` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "EX-008 — Diagnostic names live in the object header as a fixed 64-byte seqlocked snapshot…", path: "tarwin/decisions/ex/ex-008-diagnostic-names-live-in-the-object-header-as-e6f2d196")
enum DecisionEX008DiagnosticNamesLiveInTheObjectE6F2D196 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Diagnostic names live in the object header as a fixed 64-byte seqlocked snapshot; type-specific `Object.info` production is supplied by the owning object implementation behind the generic syscall provider.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        The ABI requires thread-safe names on every object and versioned per-type topics, but does not prescribe kernel storage or dispatch shape. Fixed caller-free storage avoids allocation; the boundary keeps Node/Endpoint/etc. formats with their owners.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 588, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
