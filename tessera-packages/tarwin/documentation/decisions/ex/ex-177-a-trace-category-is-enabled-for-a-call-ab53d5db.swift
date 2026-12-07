import DocKit

/// DocKit conversion of `EX-177` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "EX-177 — A trace category is enabled for a call when its bit of the shared bitmap…", path: "tarwin/decisions/ex/ex-177-a-trace-category-is-enabled-for-a-call-ab53d5db")
enum DecisionEX177ATraceCategoryIsEnabledForAB53D5DB {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        A trace category is enabled for a call when its bit of the shared bitmap (`KernelDiagnosticsSpace.enableRegion`, a power of two of 8 to 16,384 bytes, written by the trace service) is set and the calling process holds `tessera.trace` (`DiagnosticsMachine.callerMayTrace`). The bit is LT-037's: the 64-bit FNV-1a hash of the name, its halves exclusive-ored, reduced to the bitmap's size. A process without the entitlement sees every category disabled and its events are dropped without being counted; an empty category is never enabled.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        LibTessera 20.1 puts the check in a shared-page bitmap and names the entitlement; `TraceCallContext` makes a disabled category a silent drop, never an error.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 967, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
