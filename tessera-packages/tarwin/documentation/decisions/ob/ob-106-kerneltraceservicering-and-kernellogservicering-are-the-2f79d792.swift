import DocKit

/// DocKit conversion of `OB-106` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "OB-106 — KernelTraceServiceRing and KernelLogServiceRing are the consuming composition…", path: "tarwin/decisions/ob/ob-106-kerneltraceservicering-and-kernellogservicering-are-the-2f79d792")
enum DecisionOB106KerneltraceserviceringAndKernellogserviceringAreThe2F79D792 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `KernelTraceServiceRing` and `KernelLogServiceRing` are the consuming composition boundaries of the canonical per-CPU kernel trace rings and the single kernel log ring. Each binds the untrusted shared-memory view to a noncopyable drain cursor initialized from the ring's published tail, copies and validates one fixed record before delivery, treats sink refusal as backpressure, and releases the shared tail only after acceptance. `KernelTraceDrain` completes the kernel-ring cursor set with `KernelLogDrain` and `UserTraceDrain`; all three can resume at an explicit tail.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        OB-073 requires a service that starts reading an unattended ring to begin at its tail, but kernel trace rings had only a shared view and tests reimplemented consumption by hand, while kernel logs had a drain that always began at zero. A replacement service starting at zero either replayed released evidence or rejected the ring as corrupt after unattended overwrite. Making the composed end canonical removes that repeated wiring without deciding mapping lifetime or the service's export format; the Perfetto exporter remains a consumer of validated records. The scale benchmarks measure composed service steps on 64-record and 65,536-record rings after 20,000 records of history.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 3083, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
