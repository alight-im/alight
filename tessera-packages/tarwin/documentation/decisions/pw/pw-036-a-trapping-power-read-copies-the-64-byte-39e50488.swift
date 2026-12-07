import DocKit

/// DocKit conversion of `PW-036` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PW-036 — A trapping Power.read copies the 64-byte record from the kernel's mapping of the power…", path: "tarwin/decisions/pw/pw-036-a-trapping-power-read-copies-the-64-byte-39e50488")
enum DecisionPW036ATrappingPowerReadCopiesThe39E50488 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        A trapping `Power.read` copies the 64-byte record from the kernel's mapping of the power page under the same sequence rule as a mapping reader (PW-003) and fails when nothing has been published yet.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        The system-call table carries `Power.read` for callers that cannot map the page; serving it from the page itself keeps one source for both readers.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1820, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
