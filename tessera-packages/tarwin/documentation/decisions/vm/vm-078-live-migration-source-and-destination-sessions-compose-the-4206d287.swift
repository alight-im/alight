import DocKit

/// DocKit conversion of `VM-078` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "VM-078 — Live-migration source and destination sessions compose the transfer and authenticated…", path: "tarwin/decisions/vm/vm-078-live-migration-source-and-destination-sessions-compose-the-4206d287")
enum DecisionVM078LiveMigrationSourceAndDestinationSessions4206D287 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Live-migration source and destination sessions compose the transfer and authenticated control plane in ownership lockstep. Both halves are exposed read-only outside the session; memory and state frames forward unchanged because they move no ownership, while prepared, commit, abort, abandon and retire exist only as session operations that preflight both sides and move the checkpoint or installation in the same operation as the control record. Destination positions carry the transfer's exact stream frontiers, prepared exists only when the transfer itself is prepared, commit acknowledgment requires caller durability evidence, and retransmission remains the control plane's exactly-once answer.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 24.4 separates byte transfer from ownership decisions but does not say which object prevents the two from diverging. A caller that can mutate either half directly can emit commit before the checkpoint commits, accept prepared without preparing the checkpoint, or discard an installation without its control fact. One composition boundary makes every ownership record grounded in transfer evidence and every ownership-moving transfer transition coincident with its authenticated record. Tests: `TVMMTests/MigrationSession.swift`.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 86, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
