import DocKit

/// DocKit conversion of `ST-019` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "ST-019 — Background block bandwidth is a decaying completed-block window shared by the whole device.", path: "tarwin/decisions/st/st-019-background-block-bandwidth-is-a-decaying-completed-block-6c39b689")
enum DecisionST019BackgroundBlockBandwidthIsADecaying6C39B689 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Background block bandwidth is a decaying completed-block window shared by the whole device. While foreground work exists, Background yields when `7 * background >= foreground` (the exact integer form of a one-eighth share), compared as `background >= ceil(foreground / 7)`. Counters saturate on addition and halve together until below 2^32 blocks, so one very large or long-running request cannot wrap arithmetic or make the window a lifetime average. When Background is below that floor, the scheduler reserves the final lane of a multi-lane hardware queue for it; a single-lane queue instead ranks one deficit Background request ahead of ordinary foreground work but behind deadline and replay ordering.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §20.2 requires an adaptive bandwidth share but does not provide a device timing or byte-rate oracle. Completed blocks are proportional to bytes on one fixed-block-size device and are available at the terminal completion that already serializes scheduler state. A throttle share is a progress guarantee as well as a cap: without lane reservation, saturated foreground queue depth can consume every newly free lane before lower-priority Background work is even considered. The floor therefore guarantees Background progress when its recent share is low, while saturating/decaying arithmetic preserves fail-operational behavior for theoretically huge requests without adding a clock dependency to the queue fast path.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1377, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
