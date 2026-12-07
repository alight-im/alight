import DocKit

/// DocKit conversion of `EX-132` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "EX-132 — System-call entry and exit (sections 27.3 and 28.2) are raised through a hook site, the…", path: "tarwin/decisions/ex/ex-132-system-call-entry-and-exit-sections-27-3-f54eb7e3")
enum DecisionEX132SystemCallEntryAndExitSectionsF54EB7E3 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        System-call entry and exit (sections 27.3 and 28.2) are raised through a hook site, the `CallObserver` argument of `dispatchCall` and of the three architecture entries: `callEntered(number:words:)` before the handler and `callExited(number:words:result:)` after it, on the calling thread. Every call that passed the origin check is reported, including one refused before a handler ran: with no argument words for a number no handler owns, and with the register-passed words when the tail could not be copied. `words` are the gathered arguments in the call's logical order, so an argument passed in the tail is reported as itself, not as the tail's address. A call from outside LibTessera's code is not reported. The entries without the argument dispatch with an empty observer that compiles away.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        The spec names the hook's context (call number, arguments, results) but not where it is raised or what a refused call reports. `tarwin-probe` and `tarwin-trace` depend on the system-call layer, so the layer cannot call them; a statically dispatched observer keeps the dependency one-way and costs an unobserved kernel nothing (the dispatch benchmarks are unchanged). A tracer needs the calls that fail as much as those that succeed; a bad-origin trap is not a system call but the end of the process (`TARWIN-S0001`), which the security path reports.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 922, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
