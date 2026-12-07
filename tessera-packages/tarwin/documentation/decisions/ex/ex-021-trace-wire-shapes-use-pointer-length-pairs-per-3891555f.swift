import DocKit

/// DocKit conversion of `EX-021` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "EX-021 — Trace wire shapes use pointer/length pairs per string field: enabled/end (category)…", path: "tarwin/decisions/ex/ex-021-trace-wire-shapes-use-pointer-length-pairs-per-3891555f")
enum DecisionEX021TraceWireShapesUsePointerLength3891555F {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Trace wire shapes use pointer/length pairs per string field: enabled/end (category), begin/instant (category, name, args), counter (+value), flow (+flowId, phase with Begin=0, Step=1, End=2 validated). Caps: category 64 bytes, name 128, args 4096 — a record must be bounded and the spec sets none. Validation errors surface even for disabled categories; a valid event on a disabled category is dropped without error. Flow phases above 2 are InvalidArgument.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        The spec defines the calls but no caps, wire shapes or the interaction between validation and the disabled fast path; the caps mirror the log record bounds and validation-first matches the other providers.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 703, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
