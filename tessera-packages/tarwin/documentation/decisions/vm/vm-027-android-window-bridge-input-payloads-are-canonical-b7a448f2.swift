import DocKit

/// DocKit conversion of `VM-027` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "VM-027 — Android window-bridge input payloads are canonical complete Linux-input updates: one or…", path: "tarwin/decisions/vm/vm-027-android-window-bridge-input-payloads-are-canonical-b7a448f2")
enum DecisionVM027AndroidWindowBridgeInputPayloadsAreB7A448F2 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Android window-bridge input payloads are canonical complete Linux-input updates: one or more ordinary little-endian evdev type/code/value triples followed by exactly one terminating `EV_SYN/SYN_REPORT/0` triple, bounded by the existing 64 KiB window-message payload. AndroidWire supplies constructors for key/button, relative pointer and wheel, absolute tablet and type-B multitouch updates; multitouch frames carry at most 64 contacts, slots must fit the nonnegative signed evdev value range, tracking identifiers below -1 are invalid, and one frame may not mention a slot twice. Input uses a strict host-to-guest sequence independent of guest requests. Host send failure and Android injection failure are definite prepublication backpressure that keep the same sequence for retry; the guest commits the sequence only after complete delivery, so replay, gaps, partial updates, malformed payloads and closed-window input have no effect.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 24.5 requires the guest agent to bridge input but does not choose the private payload representation or ordering contract. Reusing evdev triples is exact for Android's Linux input layer and avoids inventing a second input ABI; requiring one complete report per message preserves evdev's atomic-update boundary inside an ordered message channel. Strict sequencing is necessary because input is stateful: accepting a later frame after a lost contact or key transition would corrupt the input state rather than merely lose data. Treating definite send/injection failure as retryable prepublication preserves exactly-once ownership without adding a second acknowledgement round to an already ordered authenticated channel.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1558, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
