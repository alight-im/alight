import DocKit

/// DocKit conversion of `MM-196` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "MM-196 — §16.1's copy-on-write transfer of a large page-aligned channel message is…", path: "tarwin/decisions/mm/mm-196-16-1-s-copy-on-write-transfer-of-db528475")
enum DecisionMM196161SCopyOnWriteDB528475 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        §16.1's copy-on-write transfer of a large page-aligned channel message is `MemoryMessageCaptures` (`tarwin-mm/calls`, `TarwinMMCalls`), given to channels as `MemoryChannelTransfers` (`TarwinMMChannelTransfers`, the `ChannelPageTransfers` of tarwin-ipc). A capture is one memory object holding the message from its page 0, named by a token in a `MessageCaptureTable` (`TarwinMM`) over storage the composition gives; the token carries the slot's generation, so a released token names nothing. Where the whole message lies in one readable mapping of an anonymous object or a clone that names no file, the capture is a copy-on-write slice of that object's pages and no byte moves. Otherwise (a message across mappings, file, device, contiguous or pinned memory, a shared-slice mapping, a pointer the address space does not map as given, or writers that cannot be stopped) the bytes are read through the user copy routine into a new anonymous object; a fault there is `invalidUser`. A full table or exhausted memory is `internalFailure`. A release whose object cannot be destroyed yet keeps its slot and is finished before the next capture or release. Captured objects are owned by the table and are not recorded as a process's internal objects.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        The channel queue refuses an eligible message it cannot capture instead of copying it, so every eligible message must be capturable: the copy is the same snapshot with the same faults. A file-naming clone needs its file kept open, which the capture does not own; the kinds left out are either never shareable (pinned, physical) or share frames with objects the mapping does not name. One object per capture keeps capture, read and release constant in the number of captures.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1705, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
