import DocKit

/// DocKit conversion of `VM-075` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "VM-075 — A live-migration source transfer composes iterative memory precopy, terminal…", path: "tarwin/decisions/vm/vm-075-a-live-migration-source-transfer-composes-iterative-memory-2c2e65d2")
enum DecisionVM075ALiveMigrationSourceTransferComposes2C2E65D2 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        A live-migration source transfer composes iterative memory precopy, terminal stop-and-copy and stopped-state emission as one Checkpoint-owned operation. `MigrationSourceTransfer` holds only sequence and frontier positions: the initial image resumes at its contiguous accepted-page frontier, dirty passes remain under the embedder's convergence policy, memory finish is emitted once after the final dirty copy, state resumes at the VM-074 object frontier, and Checkpoint evidence changes only after the corresponding frame is accepted. A transport failure leaves the operation retryable without asking an already stopped machine to stop again; abandonment remains possible only until commit. Authentication, the host-to-host channel and destination installation remain outside this type.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 24.4 requires live migration but does not define how the memory and stopped-state streams relate to machine ownership. Composing them ad hoc could finish memory before the final dirty copy, mark an owner saved before the transport accepted it, stop an already stopped machine again on retry, or commit without durable evidence. A small source-side state machine makes those orderings and retransmission positions local and testable while preserving the separation between wire format, authenticated transport and machine backend.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 320, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
