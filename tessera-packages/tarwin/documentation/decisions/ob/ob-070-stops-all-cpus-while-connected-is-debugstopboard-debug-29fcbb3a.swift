import DocKit

/// DocKit conversion of `OB-070` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "OB-070 — \"Stops all CPUs while connected\" is DebugStopBoard…", path: "tarwin/decisions/ob/ob-070-stops-all-cpus-while-connected-is-debugstopboard-debug-29fcbb3a")
enum DecisionOB070StopsAllCpusWhileConnectedIs29FCBB3A {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        "Stops all CPUs while connected" is `DebugStopBoard` (`debug-image/Sources/TarwinDebugImage/StopAll.swift`): one word of generation (odd while stopped), a count of parked processors, and per processor a state word and its saved registers, in memory the composition reserves (`regionBytes`), so nothing is allocated when a debugger connects. `stopAll` takes the generation from even to odd (a second stopper loses and stops nothing), publishes the stopper's registers, signals every other processor once through the composition (a non-maskable interrupt where the architecture has one) and waits, bounded by the composition, until each has parked for this generation; if any does not, the stop is withdrawn, the ones that parked leave, and the connection is refused, so a debugger is never attached to a machine that is partly running. A signalled processor calls `park` from its interrupt entry with its interrupted registers; it stays there until the generation changes, then takes back the registers, with whatever the debugger wrote, and returns. `resumeAll` advances the generation and waits for the board to empty. A stop costs one signal per processor and no scan of anything else.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        The spec states the property, not the mechanism. A generation rather than a flag keeps a processor that is slow to leave one stop from mistaking the next for it, and keeps a late interrupt from parking a processor after the debugger left. Refusing a partial stop is the only reading under which "all CPUs" holds for every packet the stub answers. Tested with threads standing for processors (`StopAll.swift` tests; benchmark `stoppingSignalsEachProcessorOnceAtAnyMachineSize`).
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 460, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
