import DocKit

/// DocKit conversion of `LT-030` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "LT-030 — The fifteen calls of the train-private device bank (65792 to 65806) have a method each…", path: "tarwin/decisions/lt/lt-030-the-fifteen-calls-of-the-train-private-device-c72c0dd2")
enum DecisionLT030TheFifteenCallsOfTheTrainC72C0DD2 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The fifteen calls of the train-private device bank (65792 to 65806) have a method each in `DeviceKit.swift`: `deviceSlotMmioRanges`, `deviceSlotInterrupts`, `deviceSlotAllocateVectors`, `deviceSlotIommuDomain`, `deviceSlotConfigRead`, `deviceSlotConfigWrite`, `deviceSlotSetPowerState`, `deviceSlotReset`, `deviceSlotFirmwareCall`, `mmioRangeMap`, `mmioRangeGrantDoorbell`, `dmaBufferCreate`, `interruptComplete`, `fenceWait` and `fenceSignal`. This supersedes LT-012 for those calls; the public surface still has no device or fence type, and the methods carry handles and words only. Word layouts are the kernel providers' (DV-015, DV-016, `TarwinGPU.FenceCalls`). An inventory writes handles straight into the caller's `Handle` buffer (one 64-bit word each), an empty buffer is the count query, and a buffer longer than the kernel's bound (16 ranges, 2048 interrupts) is offered up to that bound and answered with `total` and `written`. Refused with `InvalidArgument` before the kernel is entered: a configuration access past 4096 bytes or not aligned to its width, a vector request of zero, above 2048 or larger than its buffer, a zero-length or wrapping mapping or DMA range, a firmware service number of 256 or more or more than 16 words in a direction. Everything that depends on an object (rights, the write filter, supported power states, page alignment, aperture bounds) is the kernel's judgement. The performance-session calls (65539 to 65542) and `probeAttach` (65544) stay without a method: no kernel provider defines their words.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 10.1 terminates a process that enters the kernel from outside LibTessera's code, so a driver's DeviceKit runtime can only reach section 19 and section 22.2 through calls that live here (PD-026 names the missing resolver); section 31 keeps them out of the public API, not out of the library. The local refusals are the ones the kernel makes without looking at an object, as in LT-008 and LT-025.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2202, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
