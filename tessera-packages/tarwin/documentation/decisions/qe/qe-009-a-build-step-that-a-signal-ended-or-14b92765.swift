import DocKit

/// DocKit conversion of `QE-009` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "QE-009 — A build step that a signal ended, or that ended with neither a product nor a…", path: "tarwin/decisions/qe/qe-009-a-build-step-that-a-signal-ended-or-14b92765")
enum DecisionQE009ABuildStepThatASignal14B92765 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        A build step that a signal ended, or that ended with neither a product nor a diagnostic, has given no verdict: the guest compile and the kernel composition are run once more, and if they end the same way the harness stops with exit 2 and records nothing. A producer that built and cannot be located afterwards ends the run the same way.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        On 2026-12-03 a kernel composition was stopped from outside mid-compile, a guest compile died of a bus error when the workspace mount dropped, and a tool lookup failed on a full disk; each was first reported as a regression of the tree. Same principle as QE-007.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2315, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
