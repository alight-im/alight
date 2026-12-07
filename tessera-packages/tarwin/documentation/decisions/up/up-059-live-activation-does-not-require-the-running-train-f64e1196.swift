import DocKit

/// DocKit conversion of `UP-059` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "UP-059 — Live activation does not require the running train to be the manifest's previous train.", path: "tarwin/decisions/up/up-059-live-activation-does-not-require-the-running-train-f64e1196")
enum DecisionUP059LiveActivationDoesNotRequireTheF64E1196 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Live activation does not require the running train to be the manifest's previous train. It requires the train to record no kernel or system-call-table change and the running kernel image and system-call table digests to equal the manifest's; when an update skipped trains those digests still prove there is no kernel or interface to replace. This supersedes the previous-train condition of UP-007; the unchanged-record and digest conditions remain. Measured: `update path choice` at two- and 52-train windows in `tarwin-update-bench`. Tests: `UpdatePathTests.anUnchangedKernelActivatesLiveFromItsExactKernelAndTable` and `SupersedeTests.aSystemBehindInTrainsButRunningTheSameKernelActivatesLive`.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §29.2 makes the recorded comparison with the previous train a way to know whether the kernel and table changed, not an extra requirement that updates be installed one train at a time. A train two releases behind can run exactly the same kernel image and table as the new one, in which case a soft or firmware reboot would replace nothing and §29.2 still says the system image is activated without rebooting. The cryptographic digests are already carried for exactly this comparison; the train label cannot add information they lack.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2875, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
