import DocKit

/// DocKit conversion of `KC-003` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "KC-003 — kcore atomic words are concrete 32-bit and 64-bit raw-layout values whose operations…", path: "tarwin/decisions/kc/kc-003-kcore-atomic-words-are-concrete-32-bit-and-29eb759e")
enum DecisionKC003KcoreAtomicWordsAreConcrete3229EB759E {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        kcore atomic words are concrete 32-bit and 64-bit raw-layout values whose operations call Swift `Builtin` atomic instructions directly; memory-order names are part of each operation rather than a runtime ordering enum. The hosted `Synchronization` module is not a kcore dependency.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 8.2 requires kcore itself to provide atomic types while the general Swift standard library is absent. Compiler builtins lower to target atomic instructions without a runtime library or hidden allocation; explicit operation names keep acquire/release ordering visible at kernel call sites and avoid orderings being supplied as untrusted runtime data.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 585, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
