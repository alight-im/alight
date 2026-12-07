import DocKit

/// DocKit conversion of `TS-166` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "TS-166 — tarwin-time/deep separates clock publication from per-CPU lane propagation but composes…", path: "tarwin/decisions/ts/ts-166-tarwin-time-deep-separates-clock-publication-from-per-9e9d7d1b")
enum DecisionTS166TarwinTimeDeepSeparatesClockPublication9E9D7D1B {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `tarwin-time/deep` separates clock publication from per-CPU lane propagation but composes them in one serialized transition. UTC steps, slews and leap smears are first published through the pinned time page and only then refresh the calling CPU lane from the time page owner's kernel snapshot; remote CPUs run the same refresh under their own lane serialization because only the owning CPU may program its architectural comparator. Suspend publishes the stopped clock and disarms the lane comparator without republishing source-clock deadlines, while resume publishes the independent sleep interval, forgets the old counter epoch and then republishes/reprograms in the new epoch. UTC deadlines remain UTC in their owners; only their currently projected Boot windows enter the deadline center.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 17.1 requires process-readable Monotonic/Boot/UTC and administrative UTC correction, while section 17.2 requires deadlines on the per-CPU comparator. It does not state the ordering across a clock transition. Publishing before reprogramming prevents timers from being derived from a clock user processes cannot yet observe; reading the page owner's snapshot rather than a second cached copy prevents user time and timer conversion diverging. Suspend cannot resample a stopped clock, and retaining source-domain deadlines is exactly the Boot-minus-Monotonic rebase TS-165 requires. Tests: `DeepClockTransitionTests`; benchmark: `testLaneRefreshBenchmark`.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 3005, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
