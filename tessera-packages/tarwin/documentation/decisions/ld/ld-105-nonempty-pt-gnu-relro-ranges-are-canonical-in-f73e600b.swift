import DocKit

/// DocKit conversion of `LD-105` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "LD-105 — Nonempty PT_GNU_RELRO ranges are canonical in the Tessera image profile: ascending and…", path: "tarwin/decisions/ld/ld-105-nonempty-pt-gnu-relro-ranges-are-canonical-in-f73e600b")
enum DecisionLD105NonemptyPtGnuRelroRangesAreF73E600B {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Nonempty PT_GNU_RELRO ranges are canonical in the Tessera image profile: ascending and disjoint by image address in program-header order, with adjacency permitted and zero-length ranges outside the ordering. The loader merges that order with the already ascending PT_LOAD table in one linear pass and rejects unordered input rather than sorting it.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin §7.1 requires PT_GNU_RELRO coverage but does not define ordering when more than one header is present. Canonical ordering preserves strictly adjacent producer output while removing a quadratic adversarial validation path; sorting in the kernel would hide malformed producer input and cost input-dependent time in a load path that must remain bounded.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1457, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
