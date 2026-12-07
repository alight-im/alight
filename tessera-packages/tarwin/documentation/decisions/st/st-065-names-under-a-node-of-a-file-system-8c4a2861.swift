import DocKit

/// DocKit conversion of `ST-065` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "ST-065 — Names under a Node of a file-system server's volume are resolved by the kernel, not by…", path: "tarwin/decisions/st/st-065-names-under-a-node-of-a-file-system-8c4a2861")
enum DecisionST065NamesUnderANodeOfA8C4A2861 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Names under a `Node` of a file-system server's volume are resolved by the kernel, not by the server (`MountedLookup`, `trfs/Sources/TRFS/MountedLookup.swift`). The walk is `ScopedWalk`, the rule TRFS volumes use, made resumable so that each lookup can be answered by a later reply; `scopedLookupBytes` is the same walk run to its end, so there is one rule. Per component the kernel sends `lookup` (the one name, answer one node number) and `getAttributes` (answer one entry, whose node number must be the one asked), and `readLink` for a link it follows; a walk that ends on a node whose attributes were not the last read (the node itself, or a directory a link climbed back to) reads them once more. The limits are the walk's: a 4,096-byte path, 255-byte names, 40 links. A server status of `notFound` is a missing name, `notDirectory` ends the walk so, any other refusal is reported as given, and a lost server ends the walk as unmounted. Both stages are private to the operation and are granted for exactly the bytes of one request.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        20.4 requires that resolution "never escapes" the `Node` and 20.5 gives server volumes "the same capability semantics"; A.5's `lookup` takes one name. Handing a server a path would make confinement the server's promise.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2551, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
