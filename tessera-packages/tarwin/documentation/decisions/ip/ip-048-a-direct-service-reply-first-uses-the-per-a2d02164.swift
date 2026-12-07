import DocKit

/// DocKit conversion of `IP-048` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "IP-048 — A direct-service reply first uses the per-thread inline area only when the whole reply…", path: "tarwin/decisions/ip/ip-048-a-direct-service-reply-first-uses-the-per-a2d02164")
enum DecisionIP048ADirectServiceReplyFirstUsesA2D02164 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        A direct-service reply first uses the per-thread inline area only when the whole reply satisfies the 128-byte/four-handle fast-path shape and that area can hold it. Any otherwise valid reply that does not fit is published to the bound channel atomically inside the direct-switch reply handoff. A bounded-queue preflight runs before handle movement; when the channel is full, Service.reply reports `ShouldWait`/`wouldBlock`, the donation and handles remain owned by the live call, and the server may retry after `WRITABLE`. Once queue publication succeeds, the scheduling-context restoration commits with it, preserving exactly-once ownership.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin section 16.4 says larger synchronous-call messages use the channel path but does not say how that path interacts with direct-switch restoration or a full bounded channel queue. Delivering after restoring the caller would create a state in which the call had completed but its reply could still be lost, while moving handles before discovering a full queue would make retry impossible. Atomic publication inside the existing `DirectSwitchCPU.reply` delivery closure is therefore the narrow composition point: scheduler state and message state either both commit or neither does. The channel path deliberately carries the reply as an ordered channel message; synchronous-call composition distinguishes inline delivery by the per-thread area size and otherwise drains the channel.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1778, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
