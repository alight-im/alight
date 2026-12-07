import DocKit

/// DocKit conversion of `EX-125` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "EX-125 — Process.launch's private kernel submission accepts at most 256 parent startup entries…", path: "tarwin/decisions/ex/ex-125-process-launch-s-private-kernel-submission-accepts-at-18adf0b4")
enum DecisionEX125ProcessLaunchSPrivateKernelSubmission18ADF0B4 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Process.launch's private kernel submission accepts at most 256 parent startup entries, or 4 KiB of 16-byte StartupEntry records. Counts above the cap are InvalidArgument before any entry memory is copied.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        LibTessera defines initialCount as u32 but does not bound it. An unbounded count would make one asynchronous launch submission validate and move a user-controlled amount of handle input; 256 entries is far above the fixed Launcher/platform tag population while bounding the pre-validation copy and arithmetic to a small constant.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 915, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
