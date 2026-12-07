import DocKit

/// DocKit conversion of `AH-054` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AH-054 — A PCI Express hierarchy on the hosted machine (PCIExpress.swift…", path: "tarwin/decisions/ah/ah-054-a-pci-express-hierarchy-on-the-hosted-machine-7068b5f6")
enum DecisionAH054APciExpressHierarchyOnThe7068B5F6 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        A PCI Express hierarchy on the hosted machine (`PCIExpress.swift`, `PCIExpressMemory.swift`), so enumeration, configuration filtering, power states, resets, message interrupts, hot-plug and surprise removal (sections 19.1, 19.2, 19.6; the section 34 device row) run against registers rather than a table of answers. `HostedPCIHostBridge` is one segment: ECAM as `HostedDeviceRegisters` and a memory aperture, both mapped with `mapDeviceMemory`. Choices where the spec is silent: only the first 256 bytes of a function hold registers (power management, MSI, MSI-X and PCI Express capabilities; no extended capabilities, which read as zero); a slot holds one device (device 0, up to eight functions) or one switch; only D0 and D3hot are offered, a write of D1 or D2 changes nothing, and D3hot to D0 resets the function unless it was made to keep its state; reset recovery is 100 ms and a power transition 10 ms in counter ticks by default (`HostedPCITiming`), during which the function reads as all ones and the access is counted (`prematureAccessCount`), so a kernel that does not wait fails a test; an absent or cut-off function, an address no register claims and an access wider than configuration space allows read as all ones (`unclaimedAccessCount`); two base address registers on one address make neither answer (`conflictingAccessCount`). A memory access finds its register by one lookup per register size in use (aligned base and size class), not by a search, and configuration access goes through a bus table rebuilt only when a bus number changes (at most 256 entries), so cost does not grow with the hierarchy (`testPCIExpressAccessesDoNotGrowWithTheHierarchy`). A message is sent with the address and data the kernel programmed: the address must be `HostedPCIHostBridge.messageAddress` (else `strayMessageCount`), the data is the machine message vector, and the sender's remapping slot is derived from its segment and requester identifier (`messageSlot`), so a vector the kernel gave another device is blocked by the machine. The MSI-X table and pending bits are a base address register of their own that the bridge holds. A hot-plug port reports through its one MSI vector (a message when an enabled event becomes latched) or, without messages, its wired line as a level. Function-level reset on a port is ignored.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Sections 19.1, 19.2 and 19.6 say what the kernel does with PCI devices and section 34 requires hot-plug and surprise removal to be tested, but nothing on the host stood for the hardware: tarwin-device's enumeration, power, reset and message programming could only be tested against per-test fakes. The limits (no extended capabilities, D0 and D3hot only, one device per link) are what PCI Express itself guarantees every function has; the recovery times are the standard's. Reading all ones is what a PCI Express root complex returns for a request nothing completes, which is what a driver sees after surprise removal.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2062, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
