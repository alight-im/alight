import DocKit

/// DocKit conversion of `ST-049` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "ST-049 — A directory entry's index key is the first 8 bytes of the name's SHA-256; a name whose…", path: "tarwin/decisions/st/st-049-a-directory-entry-s-index-key-is-the-c49efde9")
enum DecisionST049ADirectoryEntrySIndexKeyC49EFDE9 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        A directory entry's index key is the first 8 bytes of the name's SHA-256; a name whose key is taken by another name of the directory takes the next free key, and a removed name stays as a gap marker only while the following key is in use. Enumeration order is the key order and has no meaning. A directory's inode entry stores its parent and the key of its name there.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Names are up to 255 bytes and do not fit a fixed-size key; a hash keeps keys fixed-size and spreads a directory evenly, and probing with markers keeps lookup correct under collisions without a second structure (exercised by narrowing the key in tests). The stored parent makes the cycle check of a directory move and the walk of a recursive removal cost the depth and the subtree, not the history.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1656, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
