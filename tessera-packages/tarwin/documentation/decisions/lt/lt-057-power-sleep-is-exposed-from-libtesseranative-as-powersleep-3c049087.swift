import DocKit

/// DocKit conversion of `LT-057` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "LT-057 — Power.sleep is exposed from LibTesseraNative as powerSleep(_:mode:), with…", path: "tarwin/decisions/lt/lt-057-power-sleep-is-exposed-from-libtesseranative-as-powersleep-3c049087")
enum DecisionLT057PowerSleepIsExposedFromLibtesseranative3C049087 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `Power.sleep` is exposed from `LibTesseraNative` as `powerSleep(_:mode:)`, with `PowerSleepMode` (`suspendToIdle`, `connectedStandby`) and `PowerSleepOutcome` carrying the kernel's nine result words (`wakeInterrupt`, `wakeTimer`, `wakeNetworkPattern`, `wakePolicyChange`, `armingFailed`, `deviceRefused`, `platformRefused`, `platformReturned`, `recovering`). The method is a thin typed marshal: admission, wake-lock inhibition, mode support, rollback state and every device or platform refusal belong to the power policy behind the kernel's `Power` resource; the library only decodes the outcome and refuses an unknown result word as `BadState`.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Sections 26.1–3 and PW-117 define the system states and synchronous result wire but not a user-side Swift shape. Keeping wake causes in the same outcome enum as refusal results preserves the call's synchronous contract without turning a successful wake into an error, and a thin marshal keeps the kernel the single authority as in LT-055. `PowerServiceKernelTests.powerSleepReachesTheKernelDecoderWithEveryOutcome` runs both modes through the production `PowerServiceCalls` decoder on aarch64, x64 and rv64 argument passing, checks every outcome word's typed decoding and exercises the decoder's `Busy`, `Unsupported` and malformed-result paths.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2172, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
