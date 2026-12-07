import DocKit

/// DocKit conversion of `LD-158` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "LD-158 — TVISA 18.2 section order is enforced as a partial order over exactly the sections TVISA…", path: "tarwin/decisions/ld/ld-158-tvisa-18-2-section-order-is-enforced-as-5da97935")
enum DecisionLD158Tvisa182SectionOrderIs5DA97935 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        TVISA 18.2 section order is enforced as a partial order over exactly the sections TVISA names. `.tirimport` and `.tirfeat` occupy the `.data.rel.ro` position because TVISA describes that position as including them; their relative order inside that position is fixed by their own wire contracts, not by the ELF section list. ELF structural sections TVISA does not order (`.tirload`, `.tirinit`, `.dynsym`, `.dynstr` and `.note.tessera`) are authenticated and individually constrained, but do not reset or participate in the TVISA relative-order check.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin sections 7.1 and TVISA 18.2 leave the order of structural sections unstated; constraining only what TVISA orders rejects layout violations without inventing requirements. Implemented in `tarwin-loader`.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 257, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
