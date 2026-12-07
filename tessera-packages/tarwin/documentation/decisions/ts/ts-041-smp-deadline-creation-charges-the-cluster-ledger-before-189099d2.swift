import DocKit

/// DocKit conversion of `TS-041` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "TS-041 — SMP deadline creation charges the cluster ledger before creating the run-queue…", path: "tarwin/decisions/ts/ts-041-smp-deadline-creation-charges-the-cluster-ledger-before-189099d2")
enum DecisionTS041SmpDeadlineCreationChargesTheCluster189099D2 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        SMP deadline creation charges the cluster ledger before creating the run-queue reservation and rolls that charge back if queue creation fails. Queue teardown removes the exact reservation before releasing the ledger; both operations occur under the scheduler composition lock.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 12.3 requires cluster-wide admission but does not define its transaction order against per-CPU queue state. Charging first prevents an unaccounted queue reservation, while teardown cannot release a reservation that the queue still owns; the composition lock makes the postcondition exact after validation.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 867, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
