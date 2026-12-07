import DocKit

/// DocKit conversion of `OB-075` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "OB-075 — PerformanceSession objects and their four calls over the native call context live in…", path: "tarwin/decisions/ob/ob-075-performancesession-objects-and-their-four-calls-over-the-c42be7b7")
enum DecisionOB075PerformancesessionObjectsAndTheirFourCallsC42BE7B7 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        PerformanceSession objects and their four calls over the native call context live in `tarwin-trace/counters/session-kernel` (`TarwinCounterKernel`). `PerformanceSession.create` takes the scope (1 a thread, 2 a process, 3 the system) and one handle. A thread session needs a Thread handle with `Inspect`; a thread handle never leaves its process, so the thread is the caller's. A process session needs a Process handle with `Manage`: the caller's own process or one it launched. A system session needs a handle with `Inspect` to the object registered as the `Debug` resource; another resource is access denied. The handle's type is checked before its rights. The new handle carries Duplicate, Transfer, Read, Write and Inspect; `start` and `stop` need `Write`, `read` needs `Read`, and all three still answer only the creating process (OB-010).
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 28.3 says "per thread or process for its owner" without naming the handle or right that proves ownership, and names no rights for the session handle. `Manage` is the right a process handle carries only for whoever may kill the process (section 11.5; a driver's charging handle carries neither, TW-037), and a thread's `Inspect` is what its own process holds; using the capability that already exists avoids a second ownership notion. Splitting Read from Write lets a profiler hand a reading duplicate to another of its threads' components without the power to stop the session.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 465, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
