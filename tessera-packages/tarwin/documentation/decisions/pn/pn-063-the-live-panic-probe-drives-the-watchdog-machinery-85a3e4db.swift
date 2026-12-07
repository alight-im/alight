import DocKit

/// DocKit conversion of `PN-063` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PN-063 — The live panic probe drives the watchdog machinery through TarwinWatchdogEntry, not…", path: "tarwin/decisions/pn/pn-063-the-live-panic-probe-drives-the-watchdog-machinery-85a3e4db")
enum DecisionPN063TheLivePanicProbeDrivesThe85A3E4DB {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The live panic probe drives the watchdog machinery through `TarwinWatchdogEntry`, not through a detector and servicer owned by the probe: scheduling passes call `tarwin_watchdog_note_scheduled`, timer interrupts `tarwin_watchdog_timer_interrupt`, CPU bring-up `tarwin_watchdog_cpu_online`, the watchdog thread `tarwin_watchdog_arm` and `tarwin_watchdog_service`, and the panic platform's last service `tarwin_watchdog_extend`. Each machine defines the `tarwin_watchdog_platform_*` boundary by constructing its register driver for the operation; the Arm generic and WDAT drivers hold no mutable hardware ownership outside their register accesses, and parsing the probe's WDAT again only rereads the firmware table it wrote.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §30.2's evidence on a machine should exercise the same linked-kernel entries a composition links, rather than a parallel test-only composition that can diverge from them. Reconstructing these value drivers is valid because their state is the hardware registers and the immutable firmware table; it keeps the probe's machine boundary narrow without pretending a shared driver object crosses the fixed-symbol boundary.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2827, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
