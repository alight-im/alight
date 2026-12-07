import DocKit

/// DocKit conversion of `MM-093` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "MM-093 — Object-space memory-tag changes check backing and shared-window seals and split…", path: "tarwin/decisions/mm/mm-093-object-space-memory-tag-changes-check-backing-and-1554709d")
enum DecisionMM093ObjectSpaceMemoryTagChangesCheck1554709D {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Object-space memory-tag changes check backing and shared-window seals and split copy-on-write frames before updating their tags. Nonresident pages still require restoration first.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tags belong to physical frames and affect checked access; changing a shared COW frame would silently alter the independent snapshot's tags, while a sealed window must not be modified through another view. Hardware tag updates and translation invalidation remain composition responsibilities.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 813, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
