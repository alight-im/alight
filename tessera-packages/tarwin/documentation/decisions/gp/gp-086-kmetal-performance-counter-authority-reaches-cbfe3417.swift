import DocKit

/// DocKit conversion of `GP-086` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "GP-086 — KMetal performance-counter authority reaches KMetalCounterTable.open as proofs owned by…", path: "tarwin/decisions/gp/gp-086-kmetal-performance-counter-authority-reaches-cbfe3417")
enum DecisionGP086KmetalPerformanceCounterAuthorityReachesCBFE3417 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        KMetal performance-counter authority reaches `KMetalCounterTable.open` as proofs owned by the driver: every open requires a live context carrying the `performance` operation class admitted for `tessera.kmetal.performance`; a context-scoped counter additionally requires the registered hardware fact of exact per-context attribution isolation; and an adapter-wide counter requires the separate `adapterWideAuthority` proof bit because it can reveal every client's activity. The table never stores counter values, the device is the counter, at most one context holds a counter, and ending a context epoch resets every held counter through the device. A counter whose reset the device refuses becomes unregistered rather than reusable with uncertain state.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 22.10 rule 3 requires hardware performance counters without letting one client read another's activity, and section 28 requires broader authority for system-wide profiling, but the seven GPU operation entitlements of section 25.4 name no adapter-wide class. Carrying that authority as a driver-owned proof bit keeps admission independent of client claims and preserves the exact operation-word boundary rather than inventing an eighth GPU entitlement. Refusing reuse after a failed reset prevents stale cross-client counter state from becoming trusted performance evidence. Tests: `KMetalCounterTests`.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 3105, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
