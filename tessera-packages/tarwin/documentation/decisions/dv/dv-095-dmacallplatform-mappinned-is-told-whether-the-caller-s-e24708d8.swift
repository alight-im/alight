import DocKit

/// DocKit conversion of `DV-095` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "DV-095 — DmaCallPlatform.mapPinned is told whether the caller's Memory handle carries Read…", path: "tarwin/decisions/dv/dv-095-dmacallplatform-mappinned-is-told-whether-the-caller-s-e24708d8")
enum DecisionDV095DmacallplatformMappinnedIsToldWhetherTheE24708D8 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `DmaCallPlatform.mapPinned` is told whether the caller's Memory handle carries Read (`memoryReadable`), and `dma_buffer_create` passes it from the handle's rights. A translation unit with no write-only page encoding (SMMUv3 stage 1, AMD-Vi, the RISC-V IOMMU's first stage) refuses a device-write mapping of memory the caller cannot read; the call then fails like any other failed map: nothing is published to the caller and the chosen IOVA stays quarantined with its pin, charged to the calling driver's own domain, until the domain is torn down. A unit left idle and bypassing by firmware is fenced with `Smmuv3Unit.abortUntranslated` before `start`: it sets the global abort for untranslated traffic only when translation, queues and interrupts are off and no global error is latched, waits for the update to be taken, and otherwise writes nothing and reports that the unit must not be started.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §19.4 rule 1 limits a device to what its domain maps and §19.4 gives the direction from the Memory handle's rights; on such a unit a device-write page is device-readable, so mapping it for a caller without Read would let the device disclose memory the driver itself may not read. Refusing is the only outcome that widens nothing. `start` refuses a bypassing unit (DV-082), and a unit comes out of reset bypassing, so without a fence step no cold machine could be started; restricting the fence to an idle unit keeps the rule that an active unit is never taken over.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2405, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
