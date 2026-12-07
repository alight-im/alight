import DocKit

/// DocKit conversion of `TS-182` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "TS-182 — Awake clock transitions have a fixed-storage machine rendezvous.", path: "tarwin/decisions/ts/ts-182-awake-clock-transitions-have-a-fixed-storage-machine-1e612a27")
enum DecisionTS182AwakeClockTransitionsHaveAFixed1E612A27 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Awake clock transitions have a fixed-storage machine rendezvous. `DeepClockRefreshRendezvous` validates and copies an explicit target CPU list, publishes the clock before any per-CPU request, uses odd monotonically increasing tickets in atomic per-CPU mailboxes, refreshes the local target before accepting remote delivery, and reports completion only after every captured target acknowledges exactly that ticket. Refused publication requests no CPU; failed local refresh or delivery is explicit uncertainty with the ticket skipped rather than a half-visible generation. Coordinator begin/completion operations are serialized by the machine clock-transition lock, so the rendezvous itself needs no spin lock; target-CPU request and acknowledgment operations touch only atomic mailbox state. The composed UTC step, slew and leap machine forms require the initiator in the target set, carry exact local lane evidence in complete/pending results, and have interrupt-safe forms whose masking covers the counter sample, publication, local refresh and delivery-acceptance loop. Starting and polling cost the captured target count, never unrelated CPUs.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        The lane-local clock-transition half existed, but a UTC correction is machine-wide: every CPU lane carries Boot projections of UTC deadlines and every architectural comparator is CPU-local. Without a rendezvous the time composer either refreshed only the initiating CPU or relied on unstructured IPIs with no proof that remote lanes had republished before the transition was treated as complete. The primitive deliberately does not write the time page, operate lanes or own an IPI mechanism; those remain time/platform composition responsibilities. Its value is exact ordering and evidence at the layer that understands clock transitions, with no allocation and no scan of offline or otherwise unrelated CPUs. Tests: `DeepClockRefreshRendezvousTests`; benchmark: `testClockRefreshCompletionBenchmarkScansOnlyCapturedTargets`; embedded instantiation: `checkDeepClockRefreshRendezvousInstance`.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 165, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
