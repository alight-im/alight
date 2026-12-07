import DocKit

/// DocKit conversion of `PW-082` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PW-082 — For WakeLock.acquire the handle is installed and its completion reserved and posted in…", path: "tarwin/decisions/pw/pw-082-for-wakelock-acquire-the-handle-is-installed-and-a4a3e74b")
enum DecisionPW082ForWakelockAcquireTheHandleIsA4A3E74B {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        For `WakeLock.acquire` the handle is installed and its completion reserved and posted in one visit of the port, under the caller's handle-table lock; when the port has no room the handle is closed again inside the same lock and the call returns `Limit`. For `Power.scheduleWake` the completion is reserved when the alarm is scheduled, its attachment is the alarm's identifier (`WakeAlarms.upcomingID`), and the alarm keeps the port retained until the wake is delivered or cancelled. The reason is read from user memory before the power lock is taken and used only after authority and the port are decided.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        A port has no way to give a reservation back without a packet, so the reservation must be the last step that can fail; doing it with the post leaves no moment at which `Port.cancel` could find an operation whose handle is already installed. The attachment lets `Port.cancel` find the alarm in constant time. Reading user memory can fault and sleep, which a spin lock must not be held across; using the bytes only after the checks keeps §9.3.2's order observable.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1866, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
