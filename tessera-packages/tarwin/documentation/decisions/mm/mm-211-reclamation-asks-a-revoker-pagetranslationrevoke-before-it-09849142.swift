import DocKit

/// DocKit conversion of `MM-211` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "MM-211 — Reclamation asks a revoker (PageTranslationRevoke) before it takes a frame from a page…", path: "tarwin/decisions/mm/mm-211-reclamation-asks-a-revoker-pagetranslationrevoke-before-it-09849142")
enum DecisionMM211ReclamationAsksARevokerPagetranslationrevokeBefore09849142 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Reclamation asks a revoker (`PageTranslationRevoke`) before it takes a frame from a page that may be mapped: for the one page about to be compressed and for the whole of a volatile object about to be discarded. A refusal passes over that page or object for this step. The revoker is a non-escaping parameter; the step without one is for an object space none of whose pages is published.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        A frame freed while a translation names it lets its old owner read or write the next owner's memory (§13.6, §13.8). Asking per candidate keeps the cost at the pages actually reclaimed; a non-escaping closure can borrow the address space's tables without a heap allocation in the pressure thread. A volatile object is asked whole because discard takes every unpinned page of it at once.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1720, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
