import DocKit

/// DocKit conversion of `GP-042` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "GP-042 — The kernel GPU package admits performance-counter access through one session per…", path: "tarwin/decisions/gp/gp-042-the-kernel-gpu-package-admits-performance-counter-access-46b291b5")
enum DecisionGP042TheKernelGpuPackageAdmitsPerformance46B291B5 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The kernel GPU package admits performance-counter access through one session per context, stored at the context registry's slot index. Both scopes require the process's live `tessera.ember.performance` entitlement, re-queried at every read; a context-scoped session is admitted only for counter sets the trusted adapter facts mark as attributable to one context in isolation, and a request for any other set is refused rather than widened to the adapter. An ended session's slot accepts no new session, from the same context or a later one in that slot, until the driver reports the counter state reset or isolated. For capture and debugging the package holds the rules only: a capture admits commands, metadata and unprotected bytes of the capturing context alone; shader debugging needs a program whose verified-module record says it was built with debug information and either the owning process or a tool whose live Process handle carries Inspect; byte readback for inspection exists only in development builds.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Ember.md section 17 speaks of a relevant profiler entitlement and a broader one, but section 32 defines a single profiling entitlement, so it is required for both scopes and the breadth distinction is carried by scope and hardware isolation; this matches GP-019 and GP-033 in the paravirtual driver. Indexing by context slot makes context end constant-time and makes the section 29.6 rule (no client reads another's counter state) a property of slot reuse instead of a scan. Section 18 names no authority for the entitled tool; Inspect on the target process is the right LibTessera already uses for reading another process's state.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2362, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
