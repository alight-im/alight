import DocKit

/// DocKit conversion of `DV-110` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "DV-110 — Section 19.4 rule 2 says DmaBuffer.create pins a Memory object range and does not say when.", path: "tarwin/decisions/dv/dv-110-section-19-4-rule-2-says-dmabuffer-create-234a2497")
enum DecisionDV110Section194Rule2Says234A2497 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision and rationale").docHeading(1).tocID("decision-and-rationale")

        DocMarkdown(#"""
        Section 19.4 rule 2 says `DmaBuffer.create` pins a Memory object range and does not say when. The call's checks, the address choice and the mapping run under the caller's handle-table lock and the device lock with preemption disabled (DV-104 lock order), but pinning may have to bring a page back from the compressed pool, swap or a file, which waits, and it runs in the memory manager's serialization, which no device lock may be held across. `DeviceDmaHardware` and `DmaMemoryPins` (`tarwin-device/kernel`) therefore gain `prepare(_:span:)`, called by `DmaBuffer.create` in the calling thread before any lock, holding only a reference to the Memory object the handle names with the rights the access needs (`KernelCallContext.withObject`); it answers a `DmaPrepared` (the pin and the object's size, or a refusal code) or nil, the default, for a machine that pins under the lock as before. Choices: (1) under the locks the call is validated exactly as before and in the same order (domain handle, lease, Memory handle and rights, alignment), so a wrongly named call answers the same error whatever was pinned for it. (2) The pin is used only when the handle still names the object that was pinned (same koid) and for the same span; a handle replaced by another thread between the two steps answers `BadState`, and the caller's concurrent close of a handle it is using is its own race. (3) A prepared refusal is answered after those checks, with the memory manager's code (`OutOfRange`, `BadState`, `OutOfMemory`), in the place the size and range checks had. (4) A pin that was not mapped (any later refusal: no free handle, full domain, no buffer, no random word, a failed mapping) is released before the call returns, through `release(.memoryPin)`, which a preparing machine must not refuse; a pin that was mapped belongs to the buffer and is retired with it. (5) A machine that prepares is not asked `memoryBytes` or `pin` under the lock for that call. (6) The cost is one handle lookup more per call and does not depend on the mappings, buffers or groups. `DmaCreateQuery` exposes `memoryHandle` and `memorySpan` and `DmaAccess.memoryRights` is public for this. Verified by `DmaPrepareTests` (plain and translation-unit boards, error precedence, no pin kept by a refused call, a handle replaced from another thread).
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2655, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.

        The markdown row has one populated cell after its identifier, so the conversion does not invent a boundary between decision and reason.
        """#)
    }
}
