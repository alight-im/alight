import DocKit

/// DocKit conversion of `LD-067` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "LD-067 — Require every PT_NOTE file extent to begin at or after the rounded file page following…", path: "tarwin/decisions/ld/ld-067-require-every-pt-note-file-extent-to-begin-102d2336")
enum DecisionLD067RequireEveryPtNoteFileExtent102D2336 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Require every PT_NOTE file extent to begin at or after the rounded file page following all nonzero PT_LOAD file extents. This applies to the complete note segment, not only to the build-identifier or signature records inside it.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        TVISA §18.2 orders the native image with loaded sections before non-loaded metadata, and the loader already uses page-granularity file ordering for load segments and requires the build identifier after them. Admitting leading note bytes inside the final load file page lets note metadata share the image file page or reorder around the existing record checks; requiring the whole segment to follow the loaded file pages is the narrow layout reading.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1047, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
