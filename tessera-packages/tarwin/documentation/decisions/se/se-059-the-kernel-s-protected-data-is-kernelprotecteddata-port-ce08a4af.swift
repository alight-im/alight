import DocKit

/// DocKit conversion of `SE-059` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "SE-059 — The kernel's protected data is KernelProtectedData<Port>…", path: "tarwin/decisions/se/se-059-the-kernel-s-protected-data-is-kernelprotecteddata-port-ce08a4af")
enum DecisionSE059TheKernelSProtectedDataIsCE08A4AF {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The kernel's protected data is `KernelProtectedData<Port>` (`tarwin-security/security-kernel`, package `TarwinSecurityKernel`), allocation-free Embedded Swift over a `ProtectedMemoryPort` that an architecture implements (CPU count, current CPU, interrupt mask, read-only load, per-CPU alias open/store/close). It supersedes the hosted-only composition of SE-058: `HostedProtectedData` is now that type over `HostedProtectedPort`, so the hosted machine and a native kernel run one implementation. The caller gives pinned memory (a `ProtectedDataState`, the tables' free-chain links and one `GatedWriter` per CPU); the type allocates nothing. A store masks interrupts, then asks which CPU it runs on, so the writer and alias used are those of the CPU that holds the mask; a store from inside a store on the same CPU is refused `busy` instead of waiting on its own lock, and a caller on no CPU is refused `aliasOpenFailed`. `withImageRecord` is gone: a page-in that must mark its image goes through `invalidate`, which picks the writer inside the masked region. Counts (`liveImageCount`, `liveProcessCount`) are read under the store lock and are nil from inside a store.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 25.2.1 gives the mechanism per CPU; the spec is silent on its shape in code. SE-058 chose the CPU's writer before masking, so a thread moved between the two would have stored through another CPU's writer. A kernel image cannot link a hosted package, and two implementations of the gate would drift (tests `KernelProtectedDataTests` on a model port, `TarwinSecurityHostedTests` on the hosted machine; benchmark `testOperationCostDoesNotGrowWithTheTablesOrTheMachine` at 200,000 records and 512 CPUs; `security-kernel/check-embedded.sh`).
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2439, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
