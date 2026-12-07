import DocKit

/// DocKit conversion of `GP-027` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "GP-027 — Paravirtual software-lane revocation is also a terminal timeline transition, not merely a local retired bit.", path: "tarwin/decisions/gp/gp-027-paravirtual-software-lane-revocation-is-also-a-terminal-bddbcab5")
enum DecisionGP027ParavirtualSoftwareLaneRevocationIsAlsoBDDBCAB5 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Paravirtual software-lane revocation is also a terminal timeline transition, not merely a local retired bit. Revoking a lane with an uncompleted accepted frame emits one exact failed TMC1 receipt for that frame and records a scoped reset/removal fault. If reset wins before the normal pump consumes a ring-published command, revocation makes one final private-copy ownership transfer without executing it so the same exact failure exists; only a frame that entered device execution remains visible as backing/scanout drain evidence. The lane has two fixed backpressure receipt slots because one serial frame can produce at most an already retained rendered receipt followed by this terminal failure; flushing promotes the second only after the first is release-published. Revocation never drops either retained receipt, and repeated revocation is idempotent rather than a duplicate completion. A release already generated before revocation means the frame's producer ownership was completed, so no additional failure is invented.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Ember.md sections 11, 15 and 27 require drivers to complete or fail timelines during reset and teardown and never complete work that did not finish, while MosaicDisplay requires unplug/restart loss notification and drain before storage release. The prior lane kept an executed outstanding frame as drain evidence but discarded a backpressured completion and did not necessarily give either it or a ring-published but unconsumed command exact terminal timeline ownership, leaving a client waiter indeterminate. Two fixed slots are sufficient because presentation profile 1 permits one outstanding frame per lane and FIFO order means a rendered receipt already published to the lane cannot be erased by the later reset; bounded retention preserves ordering without allocation or unbounded history.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1300, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
