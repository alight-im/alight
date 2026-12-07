import DocKit

/// DocKit conversion of `ST-042` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "ST-042 — TRFS namespace enumeration, recursive unlink, directory-cycle checks and clone…", path: "tarwin/decisions/st/st-042-trfs-namespace-enumeration-recursive-unlink-directory-b8d4fa47")
enum DecisionST042TrfsNamespaceEnumerationRecursiveUnlinkDirectoryB8D4FA47 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        TRFS namespace enumeration, recursive unlink, directory-cycle checks and clone filtering are implemented in fixed state by rescanning the authenticated append-only chain. Duplicate suppression compares borrowed inline name bytes against newer records; directory ancestry is followed one newest live link at a time with the volume sector count as a corruption cutoff, and clone copies mappings only when no newer mapping or truncate barrier invalidates them. Array-returning enumeration is hosted-only; Embedded callers receive each entry through a borrowed-byte callback.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        TRFS v1 deliberately carries no mutable directory index and §8.2 forbids implicit kernel allocation, so a hash table or growable result set cannot be the authoritative kernel algorithm. Reusing the already authenticated chain preserves exact damage behavior and single-anchor atomicity without hidden storage. The sector-count cutoff is sound because a real parent chain is finite while a corrupt cycle cannot contain more distinct records than the volume can hold. This costs repeated chain scans as history grows; a future indexed format or caller-pinned enumeration scratch can reduce that cost without changing these correctness rules.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1649, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
