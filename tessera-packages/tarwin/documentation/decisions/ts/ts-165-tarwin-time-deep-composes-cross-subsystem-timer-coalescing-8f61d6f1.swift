import DocKit

/// DocKit conversion of `TS-165` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "TS-165 — tarwin-time/deep composes cross-subsystem timer coalescing in DeepDeadlineCenter: each…", path: "tarwin/decisions/ts/ts-165-tarwin-time-deep-composes-cross-subsystem-timer-coalescing-8f61d6f1")
enum DecisionTS165TarwinTimeDeepComposesCrossSubsystem8F61D6F1 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `tarwin-time/deep` composes cross-subsystem timer coalescing in `DeepDeadlineCenter`: each scheduler, timer-object or accounting owner publishes only the end of its already coalesced earliest window for one per-CPU registration, in Monotonic or Boot time. The center keeps one indexed minimum heap per clock base over caller-pinned slots, so publication, withdrawal and root lookup cost the number of deadline sources rather than the number of user timers. A conversion that cannot prove an instant is an explicit `unavailable` publication, not withdrawal or a fabricated deadline; concrete deadlines of other sources still program normally, while the uncertainty bit forbids deep idle until the owner recomputes. Monotonic windows are carried through sleep as Monotonic values and converted against the current Boot-minus-Monotonic offset at each plan.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 17.2 requires kernel coalescing and fail-closed timer behavior but does not define how independently owned timer tables meet one per-CPU architectural comparator. Scanning all user timers at interrupt or idle entry violates the performance rule, and dropping an unconvertible CPU-accounting checkpoint would silently lose a timer. Publishing only window ends keeps user-timer cost in the owner that already maintains them; the explicit uncertainty state implements TS-042 and TS-058 without confusing a stopped CPU clock with missing evidence.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 3004, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
