import DocKit

/// DocKit conversion of `AA-026` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AA-026 — aarch64 large-page publication in an unpublished stage-one root has two exact forms: a…", path: "tarwin/decisions/aa/aa-026-aarch64-large-page-publication-in-an-unpublished-stage-1bc4acf0")
enum DecisionAA026Aarch64LargePagePublicationInAn1BC4ACF0 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        aarch64 large-page publication in an unpublished stage-one root has two exact forms: a 2 MiB extent is 128 independent 16 KiB leaf descriptors with the contiguous hint bit, while a 32 MiB extent is one level-two block descriptor whose permission, shareability, access-flag, non-global and MAIR fields are the final-level encoding with only the descriptor type changed. Both forms require aligned physically contiguous extents disjoint from the table reservation and preflight occupancy/capacity before any caller-visible insertion. Executable large mappings carry the same guarded-page bit as executable small pages.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 13.2 mandates these sizes but does not define their relation to the small-page permission encoding. Keeping 2 MiB extents as independently exact leaves makes later splitting semantics-preserving; reusing the leaf permission bit layout for blocks prevents a second, divergent protection encoding. Publication remains explicitly outside live roots because section 18.3's invalidation and shootdown protocol is a separate composition boundary.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1486, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
