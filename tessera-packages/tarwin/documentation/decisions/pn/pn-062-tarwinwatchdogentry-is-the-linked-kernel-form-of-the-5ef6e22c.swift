import DocKit

/// DocKit conversion of `PN-062` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PN-062 — TarwinWatchdogEntry is the linked-kernel form of the watchdog machinery: one…", path: "tarwin/decisions/pn/pn-062-tarwinwatchdogentry-is-the-linked-kernel-form-of-the-5ef6e22c")
enum DecisionPN062TarwinwatchdogentryIsTheLinkedKernelForm5EF6E22C {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `TarwinWatchdogEntry` is the linked-kernel form of the watchdog machinery: one `LockupDetector` and one `WatchdogServicer` live in pinned memory the boot path provides, and hotplug, idle, scheduling, timer-interrupt, hard-interrupt, arm/service, suspend/resume and panic-extension call sites are the fixed `tarwin_watchdog_*` C symbols. The machine is the link-time `tarwin_watchdog_platform_*` boundary (maximum timeout, start, service, stop and debug lockup report); no callback object crosses composition boundaries. `tarwin_watchdog_service` reports the servicer result as fixed small integers because the symbol has a C interface. The panic path's `tarwin_watchdog_extend` touches the hardware only when the servicer is armed and deliberately does not update the servicer: after that call the watchdog is never fed again, so a panic path that hangs is still reset. Debug lockup reports go to the platform; release-image lockup verdicts call `tarwinPanic` directly through `TarwinPanicEntry`.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §30.2 names the machinery but does not name the symbols or the object ownership in a statically linked kernel. Fixed entries match PN-033's panic entries and keep integration a linking exercise rather than a shared Swift-object interface. Extending without updating servicer state is the panic path's one exception to progress-based servicing; refusing it when unarmed avoids touching watchdog hardware that was never started.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2826, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
