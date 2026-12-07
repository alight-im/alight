import DocKit

/// DocKit conversion of `OB-057` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "OB-057 — Intel PEBS (X64Pmu.useProfiling(area:)) is used when CPUID reports DS, DTES64 and PDCM…", path: "tarwin/decisions/ob/ob-057-intel-pebs-x64pmu-useprofiling-area-is-used-when-1ed3c4b1")
enum DecisionOB057IntelPebsX64pmuUseprofilingAreaIs1ED3C4B1 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Intel PEBS (`X64Pmu.useProfiling(area:)`) is used when CPUID reports DS, DTES64 and PDCM, IA32_MISC_ENABLE does not mark PEBS unavailable and IA32_PERF_CAPABILITIES.PEBS_FMT is 2 or more, with a page-aligned per-CPU debug store area given by the composition. It takes a free general counter of its own for the session's event, reset to one period below the wrap, with the interrupt threshold after one record. Before the PEBS baseline only retired branches and branch mispredictions are sampled this way; with it every event. The record's data address and latency are reported only for a model-specific (`raw`) event, for which adaptive records (format 4 and later) are asked for the memory group.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Formats 0 and 1 hold only the address after the sampled instruction. Which events are precise before the baseline is model-specific except for the retired branches; the memory fields mean something only for the load and store events, which are model-specific codes. A threshold of one record keeps the interrupted context the sampled one's (OB-055).
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 447, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
