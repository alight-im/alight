import DocKit

/// DocKit conversion of `EX-208` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "EX-208 — JobPolicy wire validation rejects unknown flags, every nonzero reserved byte and values…", path: "tarwin/decisions/ex/ex-208-jobpolicy-wire-validation-rejects-unknown-flags-every-8a148f4b")
enum DecisionEX208JobpolicyWireValidationRejectsUnknownFlags8A148F4B {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        JobPolicy wire validation rejects unknown flags, every nonzero reserved byte and values above the architectural process, thread and handle maxima as malformed input before quota or tightening logic. `maxQos` values above 5 are likewise malformed. Tightening compares only caller-stated axes: zero memory and CPU share inherit, while zero process count is a real empty-process policy.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin §32 gives fixed architectural limits and LibTessera §11 gives only a 64-byte record shape; treating unrepresentable values as quota exhaustion would make the same wire depend on current occupancy. Reserved words are checked individually so future kernels cannot silently reinterpret nonzero caller input. The zero semantics follow the field comments in the train ABI and preserve EX-130's width resolution.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 3021, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
