import DocKit

/// DocKit conversion of `DV-059` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "DV-059 — devicekit status is a deterministic ascending-boot-node snapshot of live registry nodes.", path: "tarwin/decisions/dv/dv-059-devicekit-status-is-a-deterministic-ascending-boot-node-320530e1")
enum DecisionDV059DevicekitStatusIsADeterministicAscending320530E1 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `devicekit status` is a deterministic ascending-boot-node snapshot of live registry nodes. Its restart count is the candidate-local restart ordinal also supplied as `RestartInfo.count`, zero before the current candidate's first restart; it is not the time-decaying failure count inside the ten-minute restart budget. Counts belong to the supervisor and are looked up by node while the registry supplies the immutable node snapshot; unknown-node counts are not output, and removal does not mutate an already taken status snapshot.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        DeviceKit §21.4 requires states, drivers, versions, power states and restart counts in `devicekit status` but does not define ordering or which restart count is meant. Diagnostics need a stable order to compare two invocations. `RestartInfo.count` is the specification's existing per-candidate restart accounting, whereas the budget failure count can decrease as the ten-minute window expires and would make a status row misleading; keeping those meanings separate prevents backoff evidence from being misrepresented as history.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1167, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
