import DocKit

/// DocKit conversion of `TS-162` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "TS-162 — DeepTicklessCPU is the portable one-shot comparator state machine of section 17.2 rule…", path: "tarwin/decisions/ts/ts-162-deepticklesscpu-is-the-portable-one-shot-comparator-state-ba1cdd52")
enum DecisionTS162DeepticklesscpuIsThePortableOneShotBA1CDD52 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `DeepTicklessCPU` is the portable one-shot comparator state machine of section 17.2 rule 3: counter sample first, clock sample second, center root third, under the same per-CPU serialization as publication and interrupt entry. It arms only absolute counter compares, never starts a periodic tick, treats an already closed window as a bounded drain-now outcome, reprograms only when the exact compare changes, and reports hardware refusal without claiming the new program. A firing interrupt or hardware-loss transition clears only local program state; deadlines survive in the center. ProcessCpu checkpoint conversion follows TS-056 and TS-058 in `deepCPUAccountingCheckpointPlan`: remaining consumed CPU nanoseconds divide by the active consumer count rounded up, zero consumers publish no architectural wake, and overflow is unavailable evidence.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        The specification names the three architectural comparators and forbids periodic ticks but does not define reprogramming, refusal or CPU-time conversion state. Keeping those transitions in one small state machine prevents each port from inventing different partial behavior. Exact-change reprogramming avoids spurious timer writes on the hot scheduler path, drain-now avoids an interrupt storm around a batch, and preserving uncertainty separately from the concrete comparator deadline keeps both timely wake-ups and deep-idle safety.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2992, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
