import DocKit

/// DocKit conversion of `PN-015` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PN-015 — A CPU that is offline, or idle with its tick stopped, is not monitored.", path: "tarwin/decisions/pn/pn-015-a-cpu-that-is-offline-or-idle-with-06e450c1")
enum DecisionPN015ACpuThatIsOfflineOr06E450C1 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        A CPU that is offline, or idle with its tick stopped, is not monitored. While the system is suspended or stopped in the kernel debugger nothing is monitored, and on resume no stall is measured from before the resume.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Such a CPU neither schedules nor takes timer interrupts by design. Without the exemptions every long idle or suspend would panic a healthy system.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2779, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
