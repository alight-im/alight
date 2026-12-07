import DocKit

/// DocKit conversion of `PN-017` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PN-017 — The hardware watchdog is serviced by a kernel thread only when the service interval has…", path: "tarwin/decisions/pn/pn-017-the-hardware-watchdog-is-serviced-by-a-kernel-025a1922")
enum DecisionPN017TheHardwareWatchdogIsServicedBy025A1922 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The hardware watchdog is serviced by a kernel thread only when the service interval has passed and the machine-wide count of completed scheduling decisions has advanced since the last service. It is never serviced from an interrupt handler, and not once the kernel has panicked.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §30.2 item 1 ties the watchdog to scheduling: a timer interrupt still fires in a kernel that has stopped scheduling, and servicing from it would defeat the watchdog.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2781, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
