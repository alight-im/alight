import DocKit

/// DocKit conversion of `TJ-005` from the Tessera implementation decision log.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "TJ-005 — swiftqd is a single-threaded poll() event loop and counts concurrency in jobs, not…", path: "tarwin/decisions/tj/tj-005-swiftqd-is-a-single-threaded-poll-event-loop-48b7e136")
enum DecisionTJ005SwiftqdIsASingleThreadedPoll48B7E136 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        swiftqd is a single-threaded `poll()` event loop and counts concurrency in jobs, not processes; every job carries `SWIFTQ_HELD=1` and toolchain shims pass through when it is set
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Single-threadedness makes `fork()` safe (no sibling thread can hold a malloc lock) and removes every lock from the design. Slot-counting in jobs with the nested-invocation passthrough is the only non-deadlocking semantics: the swift driver spawns `swiftc`/`swift-frontend` inside one build, and if children consumed slots a build could starve waiting for a slot its own parent tree holds — the flock wrapper swiftq replaces had the same passthrough for the same reason
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `docs/decisions.md`, line 12, in the Tessera implementation decision log.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
