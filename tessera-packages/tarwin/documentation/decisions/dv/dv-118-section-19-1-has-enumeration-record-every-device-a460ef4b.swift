import DocKit

/// DocKit conversion of `DV-118` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "DV-118 — Section 19.1 has enumeration record every device's MMIO resources and names hot-plug…", path: "tarwin/decisions/dv/dv-118-section-19-1-has-enumeration-record-every-device-a460ef4b")
enum DecisionDV118Section191HasEnumerationRecordA460EF4B {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Section 19.1 has enumeration record every device's MMIO resources and names hot-plug among the registry's changes; it does not say where a card that arrives after firmware ran gets its addresses. `assignHotPluggedBars` (`tarwin-device/Sources/TarwinFirmware/PciHotPlugResources.swift`) assigns them between the slot controller's `arrived` (DV-117) and the next enumeration, under the hot-plug and configuration lock. (1) Addresses come only from the two memory windows firmware programmed into the port; the kernel does not move a window, renumber a bus or take addresses from elsewhere. (2) A BAR that is not prefetchable is placed only in the non-prefetchable window. A prefetchable BAR is placed in the prefetchable window, and in the other only where every BAR that has no other window keeps its place. A 32-bit BAR is placed only below 4 GiB. Within a window the largest goes first. (3) Each BAR takes whole granules, the caller's page size, 4 KiB at least. (4) I/O BARs get nothing. (5) Every function of the card is left with memory and I/O decode and bus mastering off. (6) A BAR that could not be placed stays zero and is reported with its reason; the card's other BARs are assigned. (7) A bridge on the card is reported and nothing below it is configured. (8) Only device 0 below the port is looked at, and functions 1 to 7 only where function 0 says the device has several; ARI function numbers are not used.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Firmware sizes a hot-plug port's windows for what the slot may hold, and everything above the port (host bridge windows, IOMMU reservations, the kernel's own reserved ranges) was composed around them, so staying inside them needs no change elsewhere and cannot collide with anything. Non-prefetchable registers behind a prefetchable window may be read ahead or merged by a bridge, so the strict rule is kept although PCI Express ports rarely do either. Whole granules matter because a driver maps its apertures page by page (section 19.2): two functions of a card in two processes must not see each other's registers through a shared page. Decode stays off because it is the driver's command bit to set, as for a boot-time device after its reset. Serving the rest of a card whose one BAR has no room lets a driver that needs only the others run and tells the registry exactly what is missing. Hot-plugged bridges need bus numbers and windows of their own carved from the port's, which is a separate piece of work; refusing them visibly is better than enumerating a half-configured hierarchy.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2688, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
