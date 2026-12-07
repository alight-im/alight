import DocKit

/// DocKit conversion of `PR-005` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PR-005 — Hook dispatch brackets native probe entry with the architecture's retired-instruction…", path: "tarwin/decisions/pr/pr-005-hook-dispatch-brackets-native-probe-entry-with-the-c807b944")
enum DecisionPR005HookDispatchBracketsNativeProbeEntryC807B944 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Hook dispatch brackets native probe entry with the architecture's retired-instruction meter, rejects a wrapped meter or execution beyond the signed worst case, accepts no verdict from observing hooks, and requires packet and endpoint filters to return only their table's verdicts.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Verification is static, while the verdict controls the kernel fast path. Fail-closed dispatch prevents a mismatched image or corrupt hook binding from becoming authority.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 336, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
