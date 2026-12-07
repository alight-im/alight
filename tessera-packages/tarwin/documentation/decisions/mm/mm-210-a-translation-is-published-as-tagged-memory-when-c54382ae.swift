import DocKit

/// DocKit conversion of `MM-210` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "MM-210 — A translation is published as tagged memory when the address space was created with…", path: "tarwin/decisions/mm/mm-210-a-translation-is-published-as-tagged-memory-when-c54382ae")
enum DecisionMM210ATranslationIsPublishedAsTaggedC54382AE {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        A translation is published as tagged memory when the address space was created with memory tagging on and the frame belongs to an anonymous or clone object. File-cache, physical, contiguous-device and shared-slice-of-file frames are never tagged.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §13.11 gives tags to heap memory of a tagging process. The spec has no per-mapping tag switch; these are the object kinds whose frames the object space keeps tags for (they are what it compresses with tags).
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1719, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
