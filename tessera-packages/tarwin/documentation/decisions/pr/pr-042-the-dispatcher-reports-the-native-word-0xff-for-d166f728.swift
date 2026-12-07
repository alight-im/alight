import DocKit

/// DocKit conversion of `PR-042` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PR-042 — The dispatcher reports the native word 0xff for a hit that failed outside the image's…", path: "tarwin/decisions/pr/pr-042-the-dispatcher-reports-the-native-word-0xff-for-d166f728")
enum DecisionPR042TheDispatcherReportsTheNativeWordD166F728 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The dispatcher reports the native word `0xff` for a hit that failed outside the image's own return: a helper fault, a CPU without a frame slot, or a trap. It decodes to no verdict, so the hook point counts a failure and a filter drops. `ProbeImageExtents` keeps the text extents of attached images sorted in fixed storage; an architecture's trap handler looks the faulting program counter up there (binary search) and, on a match, resumes the dispatcher with that word instead of treating the trap as a kernel fault.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        PR-038 leaves Swift's run-time checks in probes as trap instructions, so the kernel needs one cheap, allocation-free way to tell a probe's trap from its own; a reserved non-verdict word reuses the fail-closed path the hook point already has (PR-034) instead of adding a second result channel.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 375, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
