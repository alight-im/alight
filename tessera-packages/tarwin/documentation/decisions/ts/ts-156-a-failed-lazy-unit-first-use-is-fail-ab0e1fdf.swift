import DocKit

/// DocKit conversion of `TS-156` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "TS-156 — A failed lazy-unit first use is fail-closed in the architecture ports: when the SVE…", path: "tarwin/decisions/ts/ts-156-a-failed-lazy-unit-first-use-is-fail-ab0e1fdf")
enum DecisionTS156AFailedLazyUnitFirstUseAB0E1FDF {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        A failed lazy-unit first use is fail-closed in the architecture ports: when the SVE image copy that proves the current ordinary registers cannot complete, when SME's streaming or matrix state cannot be cleared before enabling, or when x64 refuses the XFD publication that would establish the thread's mask, the port latches `stateLost` as well as refusing the enable. The x64 case is not a claim that tile bytes were copied; it means the port can no longer establish the lazy-state boundary its mask invariant requires.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 12.10 rule 3 states the lazy-unit mask invariant but not the result of a hardware failure while first use is being enabled. The ports already treat a failed switch copy or missing area as lost state because resuming as if the state had been kept can give one thread another's registers or matrix. First use has the same boundary-establishment requirement even where the intended starting state is the architecture's initial state; poisoning the port is conservative, testable and avoids silently resuming with access control or streaming status different from what the scheduler believes was published.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2493, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
