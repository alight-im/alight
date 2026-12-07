import DocKit

/// DocKit conversion of `GP-035` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "GP-035 — TvGpu log control represents subsystem and category as nonzero compile-time driver…", path: "tarwin/decisions/gp/gp-035-tvgpu-log-control-represents-subsystem-and-category-as-df27a807")
enum DecisionGP035TvgpuLogControlRepresentsSubsystemAndDF27A807 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        TvGpu log control represents subsystem and category as nonzero compile-time driver numeric IDs and level as Tarwin's canonical closed trace/debug/info/notice/warning/error/fault enumeration used as an exact triple member rather than a threshold. Each caller-owned ordered rule names one exact triple and either disables, enables or samples it; sampling has no control-input rate and is deterministic one-in-sixty-four with the first occurrence admitted, matching the kernel log policy. Rule removal leaves a hole rather than compacting, so ordinal positions cannot change accidentally, and the first live exact match wins while no match disables. Registration resolves every compile-time point into a parallel direct-indexed cached decision byte; the hot path checks that byte before formatting or emission and never scans the list. The control object stores no message or payload bytes, and platform publication ordering plus redacted emission remain service composition obligations.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Ember.md section 6.4 requires ordered subsystem/category/level log lists, first-match behavior, disabled no-match entries, one-comparison disabled checks and no disclosure through enabled categories, but does not choose the representation of subsystems, categories or sampling. Compile-time numeric IDs are exact inside a driver without making wire strings or client bytes authoritative. Cached direct-indexed decisions are necessary because scanning an ordered list on every event would make disabled logging cost grow with control history and rule count; moving resolution to rare control replacement preserves the required fast path. Hole-preserving fixed slots express ordering without implicit allocation. A single deterministic rate keeps the spec's sample action from becoming an uncontrolled per-rule precision or privacy knob, while storing no payload makes the control mechanism itself incapable of carrying another process's memory, command bytes or protected content.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1897, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
