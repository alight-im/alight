import DocKit

/// DocKit conversion of `ST-015` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "ST-015 — BlockQueue registration owns an immutable BlockLimits snapshot and validates operation…", path: "tarwin/decisions/st/st-015-blockqueue-registration-owns-an-immutable-blocklimits-41cabc62")
enum DecisionST015BlockqueueRegistrationOwnsAnImmutableBlocklimits41CABC62 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `BlockQueue` registration owns an immutable `BlockLimits` snapshot and validates operation feature/media shape before allocating ordered pending state. Validation is split into `supportsShape` (opcode, feature, LBA, extent and atomic/zone shape, available before DMA grants exist) and complete `supports`/`checkVectors` (vector count, exact bytes, directions and pinned grants), which the driver still performs on every wire request including replays.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §20.1 makes operations conditional on device support and §20.2 gives the kernel scheduler ownership of ordering, but the spec does not say where feature rejection occurs. Rejecting before enqueue prevents unsupported operations from becoming barriers or occupying scarce ordered slots behind valid foreground I/O. Keeping complete validation in the driver remains necessary because the scheduler has no access to caller vector grants and because a hostile or restarted driver must never trust even kernel-issued wire bytes blindly.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1373, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
