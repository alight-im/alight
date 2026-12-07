import DocKit

/// DocKit conversion of `LD-006` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "LD-006 — Treat section 7.5 as permitting no loader-applied state other than relative relocations…", path: "tarwin/decisions/ld/ld-006-treat-section-7-5-as-permitting-no-loader-2540d8ab")
enum DecisionLD006TreatSection75AsPermitting2540D8AB {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Treat section 7.5 as permitting no loader-applied state other than relative relocations in a kernel image: authenticated, import, runtime, dispatch, TLS and feature tables are empty, and the GPU entry count is zero.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        `tarboot` runs before the kernel loader exists, so no entity can resolve or initialize those records; accepting them would execute with stale file bytes or zero slots.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 529, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
