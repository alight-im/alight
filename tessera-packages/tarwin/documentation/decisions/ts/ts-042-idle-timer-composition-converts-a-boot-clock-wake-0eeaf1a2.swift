import DocKit

/// DocKit conversion of `TS-042` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "TS-042 — Idle timer composition converts a Boot-clock wake plan to the scheduler comparator…", path: "tarwin/decisions/ts/ts-042-idle-timer-composition-converts-a-boot-clock-wake-0eeaf1a2")
enum DecisionTS042IdleTimerCompositionConvertsABoot0EEAF1A2 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Idle timer composition converts a Boot-clock wake plan to the scheduler comparator domain using the current Monotonic/Boot sample, programs the earlier of the scheduler event and timer slack horizon, and treats an unavailable conversion as dominant. While unavailable, idle-duration prediction is zero so no deep idle state can silently discard the wake source.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Sections 12.7 and 17.2 require tickless deadline programming but do not define the cross-clock conversion or failure behavior. Using the current clock sample avoids a second timebase estimate; failing closed preserves every wake source without inventing a platform policy.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 868, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
