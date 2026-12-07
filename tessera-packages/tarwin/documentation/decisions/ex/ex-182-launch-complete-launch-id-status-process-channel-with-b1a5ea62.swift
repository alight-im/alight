import DocKit

/// DocKit conversion of `EX-182` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "EX-182 — Launch.complete(launch, id, status, process, channel): with status 0 the process and…", path: "tarwin/decisions/ex/ex-182-launch-complete-launch-id-status-process-channel-with-b1a5ea62")
enum DecisionEX182LaunchCompleteLaunchIdStatusProcessB1A5EA62 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `Launch.complete(launch, id, status, process, channel)`: with status 0 the process and channel handles (kinds process and channel, `Transfer` needed) leave the Launcher's table and are installed in the parent's, the process narrowed to Wait, Inspect, Manage and Duplicate, and the completion carries them with the process koid in `aux` (LibTessera 11.2); a nonzero status completes the launch with that error and takes no handles. `id` 0 with a nonzero status fails every request the Launcher has taken (a restarted Launcher clearing its predecessor's). The first result is 1 when the completion was delivered (the count for `id` 0), 0 when the parent's port is closed or the launch was cancelled; a cancelled launch's handles are closed in the parent's table again. A parent that has ended holds nothing: the handles are dropped. A parent whose table is full gets `TooManyHandles` (33). A stale or unknown `id` is `NotFound`; handles that are wrong leave the request open to be answered again.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        The parent must never hold a handle it was not told about, and the Launcher must be able to retry an answer it got wrong.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 972, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
