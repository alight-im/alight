import DocKit

/// DocKit conversion of `ST-059` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "ST-059 — The native kernel's Node, File and Watch objects (section 20.4) are owned by TRFSKernel…", path: "tarwin/decisions/st/st-059-the-native-kernel-s-node-file-and-watch-2f30cb5d")
enum DecisionST059TheNativeKernelSNodeFile2F30CB5D {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The native kernel's `Node`, `File` and `Watch` objects (section 20.4) are owned by `TRFSKernel` (`trfs/kernel`), a package of its own because it joins TRFS to the call context's packages, which TRFS does not depend on. `KernelFileSpace` holds the objects in slabs composition pins: a header and a record per object (volume identity, mount incarnation, object ID, rights, open mode), freed one grace period of the object space's read epoch after the last handle closed. Byte-range lock tables are taken from a pool by the first File of a file that locks and returned when no range is held or awaited; a waiting `File.lock` keeps its completion reservation in the space and completes when an unlock or a close grants it, `Cancelled` when the port cancels it or its own File closes. A Watch owns two halves of its byte share: the event queue and a staging area a `Watch.read` drains into under the gate before copying to the caller outside it, so no user copy runs under a spin lock; one reader at a time (a second gets `Busy`), and a drained batch whose copy failed becomes an overrun instead of being lost silently. Events are routed by (volume, mount, node) through a hash index; recursive watches of a mount are on one list that only recursive deliveries walk.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Sections 20.4 and 5 fix what the objects are and how handles die but not where their state lives or how a waiting lock and a watch queue meet the completion port and the user copy. Mount incarnation in the key keeps a watch or lock of an unmounted volume from matching its remount.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2528, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
