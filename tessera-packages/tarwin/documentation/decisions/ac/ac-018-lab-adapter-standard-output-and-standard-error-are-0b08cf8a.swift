import DocKit

/// DocKit conversion of `AC-018` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AC-018 — Lab-adapter standard output and standard error are redirected to <serial>.adapter.log…", path: "tarwin/decisions/ac/ac-018-lab-adapter-standard-output-and-standard-error-are-0b08cf8a")
enum DecisionAC018LabAdapterStandardOutputAndStandard0B08CF8A {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Lab-adapter standard output and standard error are redirected to `<serial>.adapter.log` in the controller-owned evidence directory, truncated afresh for each collection attempt. That file is diagnostic audit context, not a measurement and not part of the v5 receipt; workload-produced raw captures remain the per-triple `.log` files already sealed by the receipt.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 34 does not specify lab-orchestrator diagnostics. Letting an adapter inherit the controller's streams can corrupt the machine-readable PASS/FAIL report or hide controller output inside arbitrary prose, while treating operator diagnostics as evidence would confuse them with target captures. Capturing them separately preserves debugging context without changing the sealed evidence contract.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 497, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
