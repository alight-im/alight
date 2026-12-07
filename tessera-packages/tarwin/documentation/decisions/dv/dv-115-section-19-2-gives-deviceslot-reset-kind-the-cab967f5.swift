import DocKit

/// DocKit conversion of `DV-115` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "DV-115 — Section 19.2 gives DeviceSlot.reset(kind) the kinds function-level, bus and platform…", path: "tarwin/decisions/dv/dv-115-section-19-2-gives-deviceslot-reset-kind-the-cab967f5")
enum DecisionDV115Section192GivesDeviceslotResetCAB967F5 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision and rationale").docHeading(1).tocID("decision-and-rationale")

        DocMarkdown(#"""
        Section 19.2 gives `DeviceSlot.reset(kind)` the kinds function-level, bus and platform, and section 19.6 step 1 resets a failed driver's device "function-level reset where available, otherwise bus or platform reset"; neither says how a PCI function is reset, and until now the package had only the `DeviceResetHardware` protocol with no PCI implementation behind it. `PciFunctionReset` (`tarwin-device/Sources/TarwinDevice/PciReset.swift`) is that implementation over a mediated configuration bus (`PciResetBus`: aligned reads and writes of the function and of the bridge above it, and a monotonic clock), and `PciResetRoutes.discover` reads which routes a function has. Choices where the sections are silent: (1) a reset is polled, never slept: `startReset` and `pollReset` answer `uncertain` through the waits, so the slot call returns ShouldWait and the teardown path retries, with no thread blocked under the configuration lock. (2) Function reset uses the PCI Express capability when Device Capabilities advertises FLR, else the Advanced Features capability when it advertises both FLR and transactions pending; a function with neither is `unsupported`, and the kernel does not turn a function request into a bus reset (the section 19.6 fallback is the composition's choice of kind, made from `PciResetRoutes`). (3) Before the reset the command register is written to INTx-disable only, and pending transactions are given one second to drain; a function that never drains is reset regardless, since the alternative leaves a failed driver's device running. (4) The function is not accessed for 100 ms after the reset is initiated or the bus signal released (PCI Express r6 sections 6.6.1 and 6.6.2), then polled until it answers with the identity it had; one that stays silent for 60 s more, or answers with another identity, is a `fault` and its header is not written. (5) Bus reset holds Secondary Bus Reset for 2 ms and is offered only when enumeration reports that every function on and below the bridge's secondary bus is in the function's isolation group (`exclusiveBus`), so it cannot disturb another slot. (6) The kernel writes the header back (BARs, ROM, cache line, interrupt line, a bridge's bus numbers and windows, Device Control) because a reset clears addresses enumeration assigned and a driver may not write; it restores the decode enables but leaves bus mastering off, for the next driver instance to turn on inside its domain, and leaves MSI and MSI-X disabled for vector allocation to program. (7) Platform reset is `unsupported` here: a reset line belongs to the platform driver that owns it (section 19.2). A whole reset is 13 configuration writes and an idle poll reads only the clock (benchmark `PciResetTests.testBenchmarkAResetCostsTheSameHoweverLongItWaits`).
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2675, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.

        The markdown row has one populated cell after its identifier, so the conversion does not invent a boundary between decision and reason.
        """#)
    }
}
