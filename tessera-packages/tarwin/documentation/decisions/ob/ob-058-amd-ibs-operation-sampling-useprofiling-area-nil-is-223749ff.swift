import DocKit

/// DocKit conversion of `OB-058` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "OB-058 — AMD IBS operation sampling (useProfiling(area: nil)) is used when CPUID 8000_001B…", path: "tarwin/decisions/ob/ob-058-amd-ibs-operation-sampling-useprofiling-area-nil-is-223749ff")
enum DecisionOB058AmdIbsOperationSamplingUseprofilingArea223749FF {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        AMD IBS operation sampling (`useProfiling(area: nil)`) is used when CPUID 8000_001B reports FFV, OpSam and RdWrOpCnt. It samples cycle sessions only, in cycle-count mode, with the period rounded down to a multiple of 16 within the CPU's maximum count; the current count is written at each schedule-in so the period carries across context switches. IBS has no privilege filter: the interval runs in every mode and a tagged operation outside the selection's modes is dropped (OB-056).
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Operation-count mode counts dispatched operations, which is no event a session selects; cycle mode is the cycles event's period. Without a writable current count a thread with slices shorter than the period would never be sampled.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 448, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
