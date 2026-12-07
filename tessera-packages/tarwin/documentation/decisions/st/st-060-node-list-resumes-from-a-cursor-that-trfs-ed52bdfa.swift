import DocKit

/// DocKit conversion of `ST-060` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "ST-060 — Node.list resumes from a cursor that TRFS defines per snapshot kind…", path: "tarwin/decisions/st/st-060-node-list-resumes-from-a-cursor-that-trfs-ed52bdfa")
enum DecisionST060NodeListResumesFromACursorED52BDFA {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `Node.list` resumes from a cursor that TRFS defines per snapshot kind (`TrfsVolume.forEachEntry(of:in:from:body:)`): in an indexed snapshot it is the position after the last returned entry in the directory's key order, so each call costs one index descent plus the entries it returns; in a snapshot answered from the record chain it counts entries. Entries created or removed between two calls may or may not be seen, but no entry present throughout is skipped or repeated in an indexed snapshot. `parent(ofDirectory:in:)` reads the parent a directory's index record already stores, which is what routes a change to recursive watches of its ancestors.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        LibTessera 13.1 gives `Node.list` an opaque cursor and no consistency rule; a cursor that counted entries in an indexed directory would make a full listing quadratic.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2529, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
