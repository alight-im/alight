import DocKit

/// DocKit conversion of `OB-039` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "OB-039 — The kernel's observation points are one type, KernelObserver (tarwin-trace/observe)…", path: "tarwin/decisions/ob/ob-039-the-kernel-s-observation-points-are-one-type-18761d1c")
enum DecisionOB039TheKernelSObservationPointsAre18761D1C {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The kernel's observation points are one type, `KernelObserver` (`tarwin-trace/observe`), owning the trace rings and the probe hook directory. It registers six kernel-wide hook points at boot, in this order: scheduler, system-call entry, system-call exit, block, file and security audit; tracepoint, function and filter points are registered after them during startup. Each event has one report function that writes the trace record (when section 28.2 names the event) and runs the attached probe (when section 27.3 names a hook for it): context switch and wake-up, system call and block I/O do both; interrupt, page fault, network I/O, fence signal and power state are traced only; migration, file and audit events reach probes only. The architecture supplies the Monotonic clock, the retired-instruction meter and the call into a native probe image through `KernelObserverPlatform`.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Sections 27.3 and 28.2 list hooks and events separately and name no composition. One report per event keeps the two consumers from drifting apart and keeps an unobserved path at one load and test per consumer. The event sets differ exactly where the two sections differ; nothing is traced or hooked that the spec does not name.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 429, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
