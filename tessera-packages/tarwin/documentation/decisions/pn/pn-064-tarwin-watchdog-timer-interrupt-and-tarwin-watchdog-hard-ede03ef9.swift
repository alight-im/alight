import DocKit

/// DocKit conversion of `PN-064` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PN-064 — tarwin_watchdog_timer_interrupt and tarwin_watchdog_hard_interrupt take the interrupted…", path: "tarwin/decisions/pn/pn-064-tarwin-watchdog-timer-interrupt-and-tarwin-watchdog-hard-ede03ef9")
enum DecisionPN064TarwinWatchdogTimerInterruptAndTarwinEDE03EF9 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `tarwin_watchdog_timer_interrupt` and `tarwin_watchdog_hard_interrupt` take the interrupted context as a non-null argument and hand it untouched to `tarwinPanic` when a release-image lockup panics. The watchdog entries never read it; it reaches only the composition's `tarwin_panic_platform_capture`.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        A lockup is found inside the timer interrupt, NMI or pseudo-NMI that observed it. Without the frame at that boundary the panic capture falls back to the panic path's own registers and loses the interrupted state §28.4 asks the record to preserve. Both entries exist only as interrupt-handler call sites, so the frame is required rather than optional.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2848, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
