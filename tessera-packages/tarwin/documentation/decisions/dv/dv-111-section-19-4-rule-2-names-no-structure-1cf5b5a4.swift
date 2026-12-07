import DocKit

/// DocKit conversion of `DV-111` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "DV-111 — Section 19.4 rule 2 names no structure for the pins of DMA in the memory manager.", path: "tarwin/decisions/dv/dv-111-section-19-4-rule-2-names-no-structure-1cf5b5a4")
enum DecisionDV111Section194Rule2Names1CF5B5A4 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision and rationale").docHeading(1).tocID("decision-and-rationale")

        DocMarkdown(#"""
        Section 19.4 rule 2 names no structure for the pins of DMA in the memory manager. `DmaPagePins` (`tarwin-device/device-memory`, `TarwinDeviceMemory`) keeps them over caller-pinned storage, and `MemoryDmaPins` is the `DmaMemoryPins` over it and a `DmaMemoryGate` the composition supplies (entry into the memory serialization, the worker's wake, random words, peer consent, recording). Choices: (1) `prepare` pins with `MemoryComposition.pinObject`, which restores compressed, swapped and file-backed pages, commits untouched ones zeroed and copies a frame shared copy-on-write, so the device writes the object alone; destroying the object waits for the release. (2) The memory manager pins for a device that may write whatever the access asked, so a sealed or read-only object is refused (`BadState`) for device-read mappings too; device and firmware memory and objects without a binding are refused the same way. (3) The span must be whole pages of the memory manager inside the object (`OutOfRange`); no slot, no frame words, a span larger than one pin holds or pages that cannot be made resident answer `OutOfMemory`, and a refusal leaves nothing pinned. (4) The physical address of every page is recorded at the pin (frame position times page size above the frame memory's base, or a lease's address), in chunks of frame words from a free list: one chunk for a pin of up to `chunkWords` pages, a root chunk of leaf chunks above that, so one pin holds at most `chunkWords` squared pages and `frame(pin:page:)` is two reads under the device lock with no memory-manager state touched. (5) A token is the slot's use count and index, and `release` is a compare-exchange followed by a push on a lock-free list, so a token of an earlier use or one released twice changes nothing and release runs in any context; the pages stay pinned until `drain` in the memory worker, which visits released pins only. (6) Pin, frame, release and drain do not depend on the live pins (benchmark `DmaPagePinBenchmarkTests`, 16 against 8192 standing pins); a pin costs its pages. Verified by `DmaPagePinTests` and `MemoryDmaPinsTests` against a real `MemoryComposition`, and compiled freestanding for the three targets (`device-memory/check-embedded.sh`).
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2656, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.

        The markdown row has one populated cell after its identifier, so the conversion does not invent a boundary between decision and reason.
        """#)
    }
}
