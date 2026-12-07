import DocKit

/// DocKit conversion of `IP-085` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "IP-085 — The IPC boundary's fused server reply is DirectSwitchCPU.replyAndWaitResult…", path: "tarwin/decisions/ip/ip-085-the-ipc-boundary-s-fused-server-reply-is-9ce2fd45")
enum DecisionIP085TheIpcBoundarySFusedServer9CE2FD45 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The IPC boundary's fused server reply is `DirectSwitchCPU.replyAndWaitResult` (`tarwin-ipc/Sources/TarwinIPCChannels/DirectSwitch.swift`), returning IPC's `DirectSwitchReplyWait`; the operation is deliberately not named `replyAndWait`. `TarwinSched.BootstrapCPU` already has a fused `replyAndWait` of the same semantics whose result is the scheduler's own `ReplyWait`, and `tarwin-sched` may not depend on IPC, so it cannot return the IPC enum or witness the boundary itself. `SchedulerBridge` is the single conversion point: `.failed`, `.replied` and `.parked` map one for one, while a scheduler without the operation keeps the boundary default (an ordinary reply, server left schedulable).
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 16.4 requires the direct reply switch and IP-082 requires the replying server to be waiting again before the next caller arrives. If the boundary kept the colliding name and result type, the production scheduler would silently use the fallback rather than its audited fused transition; a distinct IPC-facing name makes the adaptation explicit without making the lower scheduler layer depend on IPC. `ServiceWaiterTests.testProductionSchedulerReplyAndWaitFeedsTheNextDirectCall` proves the converted receiver is immediately consumable by the next direct call.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2546, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
