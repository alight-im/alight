import DocKit

/// DocKit conversion of `ST-003` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "ST-003 — Recursive TRFS directory removal enumerates only the affected subtree, never follows…", path: "tarwin/decisions/st/st-003-recursive-trfs-directory-removal-enumerates-only-the-1e94ca00")
enum DecisionST003RecursiveTrfsDirectoryRemovalEnumeratesOnly1E94CA00 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Recursive TRFS directory removal enumerates only the affected subtree, never follows links, rejects duplicate/root directory references as corruption, and publishes every whiteout in one anchor transaction. Nonempty directory removal without the recursive flag fails before publication.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        TRFS v1 has no parent or subtree index and LibTessera requires recursive deletion to be atomic within a volume. The scan is proportional to the entries being removed rather than unrelated history beyond the format's existing chain walk; a single anchor is necessary because intermediate half-removed namespaces would violate rename/delete atomicity.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1361, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
