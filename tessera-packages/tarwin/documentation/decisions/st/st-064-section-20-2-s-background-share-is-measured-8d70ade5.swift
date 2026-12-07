import DocKit

/// DocKit conversion of `ST-064` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "ST-064 — Section 20.2's Background share is measured over contended, recent work (tarwin-block, Queue.swift).", path: "tarwin/decisions/st/st-064-section-20-2-s-background-share-is-measured-8d70ade5")
enum DecisionST064Section202SBackgroundShare8D70ADE5 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Section 20.2's Background share is measured over contended, recent work (`tarwin-block`, `Queue.swift`). A completed transfer adds its blocks to the foreground or Background count only if the other side (foreground is UserInitiated and above; the other side of foreground is Background) had scheduled work at some time while the transfer was in flight: at issue, arriving since (each operation records the other side's arrival count when it is issued), or at completion. Work done with the device to itself is not counted, so Background that ran on an idle device is not held for it when foreground work returns, and a foreground history with no Background waiting earns Background no extra lane. The counts live in a window of 64 MiB of blocks (`shareWindow`, at least 64 blocks): both are halved while either, or their sum, reaches it, which keeps the ratio and bounds how long any one completion is remembered. The share itself (one eighth, with a reserved lane below it) and the rule that Background is unthrottled while no foreground work is scheduled are unchanged. Default and Utility work is on neither side.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        20.2 says the share "rises when the device is idle and falls when foreground I/O is pending" and gives no measure. Lifetime counts made Background pay, at seven blocks to one, for everything it wrote on an idle device, and gave it a lane beside foreground work for as long as it took to catch up with years of foreground history.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2550, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
