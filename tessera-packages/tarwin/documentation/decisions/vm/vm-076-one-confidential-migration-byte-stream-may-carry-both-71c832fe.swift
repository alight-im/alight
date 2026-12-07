import DocKit

/// DocKit conversion of `VM-076` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "VM-076 — One confidential migration byte stream may carry both authenticated migration streams.", path: "tarwin/decisions/vm/vm-076-one-confidential-migration-byte-stream-may-carry-both-71c832fe")
enum DecisionVM076OneConfidentialMigrationByteStreamMay71C832FE {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        One confidential migration byte stream may carry both authenticated migration streams. TVMA byte-stream framing is shared between the selective `MigrationAuthenticatedEnvelopeAssembler` and `MigrationAuthenticatedEnvelopeDemultiplexer`; the latter frames memory and stopped-state envelopes in transport order and returns each unchanged with its stream kind. Framing validates only the bounded envelope grammar and never substitutes for authentication or either receiver's sequence ordering. Cross-stream transport order is not a migration correctness relation.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 24.4 requires host-to-host live migration but does not prescribe the number of connections. Since the revision-1 authenticated envelope already binds its stream, direction, epoch and sequence, requiring two connections would add setup and failure modes without adding isolation; permitting one connection is safe because demultiplexing cannot route bytes into a receiver before the corresponding authenticated acceptance operation proves them. Keeping the selective assembler preserves the fail-fast composition for separate connections.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 321, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
