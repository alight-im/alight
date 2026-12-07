import DocKit

/// DocKit conversion of `MM-063` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "MM-063 — Memory.map accepts a File handle by acquiring a stable storage backing while the File…", path: "tarwin/decisions/mm/mm-063-memory-map-accepts-a-file-handle-by-acquiring-e106e827")
enum DecisionMM063MemoryMapAcceptsAFileHandleE106E827 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `Memory.map` accepts a File handle by acquiring a stable storage backing while the File object is pinned: an opaque pager object identity plus byte size, retained independently of handle close and released exactly once after the mapping-owned memory object is destroyed. Shared file mappings create one whole-file memory object and map the caller window; Private clones the whole file object because pager holes are object-relative. Private Memory mappings likewise clone through the composition context, which owns compressed/swap retention. Internal objects are fixed-capacity mapping-owned records whose lifetimes count mapped bytes, not mapping records; partial unmaps erode them and destruction at zero uses the composition's full compressed/swap/pager ownership, with later retry if destruction cannot complete. `MappingInfo.objectId` for these internal objects names the source Memory or File kernel object, while zero remains reserved-only. Mapping records store the write/execute authority validated at map time (Private supplies write authority itself), and `Memory.protect` reuses that per-record authority rather than re-resolving a handle the call does not carry.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        LibTessera §6.3 makes file-backed write mappings write-back and Private mappings copy-on-write, but file mount/epoch/node identity belongs to storage composition, not memory. An acquire/release backing handoff is therefore the narrowest boundary. Internal objects have no user handle, so byte-exact ownership is the only destruction rule that remains correct across partial unmaps and splits; counting records would either destroy early or leak. Protect has no source handle argument, so retaining the authority already validated by map is the only meaning of “the same right checks” that does not invent a handle resurrection path.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 727, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
