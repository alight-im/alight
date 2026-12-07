import DocKit

/// DocKit conversion of `IM-059` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "IM-059 — The shootdown conformance probe reads the probe address in the remote-call interrupt…", path: "tarwin/decisions/im/im-059-the-shootdown-conformance-probe-reads-the-probe-address-e63ff6f2")
enum DecisionIM059TheShootdownConformanceProbeReadsTheE63FF6F2 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The shootdown conformance probe reads the probe address in the remote-call interrupt itself, on the exception stack of the processor the probe targets, rather than deferring the read to a per-processor thread. The read is exactly what the probe proves of that processor's cached translations, and the second round's withdrawn byte is a kernel fault in either context, which is what the probe intends. The preemption conformance probe keeps its pair-of-spinning-threads shape, but placement is the coordinator's and the composition has no pinning interface, so the pair is not guaranteed to share a processor: the probe's pass evidence is the machine's timer interrupts and mutual progress, which is necessary but not sufficient evidence of same-processor preemption. A faithful SMP preemption probe needs either a placement-pinning interface or a probe redesign and is pending.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        TarwinSchedKernel owns placement (section 12.8); the composition cannot force two threads onto one processor through any interface the scheduler exposes. Deferring the shootdown read to a thread no longer pins the read to the processor either, so the interrupt context is the only composition that keeps the probe exact.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 3057, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
