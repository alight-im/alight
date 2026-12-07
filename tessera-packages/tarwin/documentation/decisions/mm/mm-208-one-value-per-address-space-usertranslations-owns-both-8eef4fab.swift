import DocKit

/// DocKit conversion of `MM-208` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "MM-208 — One value per address space, UserTranslations, owns both its UserPageTable and its…", path: "tarwin/decisions/mm/mm-208-one-value-per-address-space-usertranslations-owns-both-8eef4fab")
enum DecisionMM208OneValuePerAddressSpaceUsertranslations8EEF4FAB {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        One value per address space, `UserTranslations`, owns both its `UserPageTable` and its record of large translations, and the tables are the authority: after any edit of a range, a recorded large translation the tables no longer hold whole is dropped from the record; an extent is merged only when the record has a slot for it.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §13.2 requires a large page to be split before an operation on part of it. With two owners the record and the tables could disagree, and an unrecorded large translation could never be found again to be split.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1717, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
