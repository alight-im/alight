import DocKit

/// DocKit conversion of `OB-119` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "OB-119 — The remote stub reports vContSupported+ and implements the bounded all-stop subset of…", path: "tarwin/decisions/ob/ob-119-the-remote-stub-reports-vcontsupported-and-implements-the-e2901b5c")
enum DecisionOB119TheRemoteStubReportsVcontsupportedAndE2901B5C {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The remote stub reports `vContSupported+` and implements the bounded all-stop subset of `vCont`: `vCont?` reports `c` and `s`; `vCont;c` and its all-thread form resume the machine; `vCont;s:<thread>` selects that processor for the step directly, with thread zero naming the composition's choice. Action lists, all-thread stepping and per-thread continue actions are unsupported rather than approximated.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        LLDB's modern continue path uses `vCont` when the stub advertises it. Before this milestone the stub answered only the legacy `c` and `s` packets, so a debugger either probed a capability the implementation did not have or fell back away from the packet shape it uses for threaded targets. The subset is exact rather than a compatibility façade: a kernel debug stop is all-stop, so one continue is the whole machine and a step may name at most one processor. Accepting action lists or `c:<thread>` would imply independent processor control the transport deliberately does not provide.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 143, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
