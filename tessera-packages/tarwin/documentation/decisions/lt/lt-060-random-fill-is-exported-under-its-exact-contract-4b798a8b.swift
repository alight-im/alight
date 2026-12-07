import DocKit

/// DocKit conversion of `LT-060` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "LT-060 — Random.fill is exported under its exact contract spelling as ThreadRandom.randomFill…", path: "tarwin/decisions/lt/lt-060-random-fill-is-exported-under-its-exact-contract-4b798a8b")
enum DecisionLT060RandomFillIsExportedUnderIts4B798A8B {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `Random.fill` is exported under its exact contract spelling as `ThreadRandom.randomFill`; the short `fill` spelling is not a second user-facing name. The generator object remains explicit because Tarwin generates bulk bytes in per-thread state and LibTessera's no-allocation profile gives it no hidden thread-local object to create or own. The kernel entry remains only the train-private seed form of `TarwinCall.randomFill`; arbitrary-length output is produced in the caller's thread and reseeded when the generation page changes.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        LibTessera.md sections 2.2, 19 and 23 name `randomFill` as part of the surface, while Tarwin.md section 31 replaces a bulk-output kernel call with per-thread generators. Naming the generator's method exactly makes the surface discoverable and auditable without implying that a second bulk system call exists. `RandomKernelTests` proves the behavior on the kernel generator on every ISA: one seed entry per thread, no entry for later draws, distinct streams, zeroed failures and snapshot reseeding; the target probe repeats the no-trap fast path across the real trap boundary.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2842, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
