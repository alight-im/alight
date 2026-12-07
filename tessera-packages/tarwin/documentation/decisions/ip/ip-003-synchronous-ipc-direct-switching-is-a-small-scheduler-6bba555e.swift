import DocKit

/// DocKit conversion of `IP-003` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "IP-003 — Synchronous-IPC direct switching is a small scheduler boundary inside tarwin-ipc…", path: "tarwin/decisions/ip/ip-003-synchronous-ipc-direct-switching-is-a-small-scheduler-6bba555e")
enum DecisionIP003SynchronousIpcDirectSwitchingIsA6BBA555E {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Synchronous-IPC direct switching is a small scheduler boundary inside `tarwin-ipc`: opaque receiver and donation tokens, atomic message delivery callbacks, withdrawal before use, reply, and revocation. IPC state and message code are generic over that boundary; one composition-edge file binds the production `BootstrapCPU` tokens to it.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 16.4 requires direct same-CPU switching and exact scheduling-context donation, but does not define a package boundary. Opaque tokens let the scheduler reject stale withdrawal, double reply and late cancellation without exposing its thread state. Keeping the state machine generic tests IPC independently of scheduler policy, while the single downward bridge prevents a parallel scheduler model or a lower-layer dependency on IPC.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 679, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
