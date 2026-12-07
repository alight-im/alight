import DocKit

/// DocKit conversion of `KC-030` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "KC-030 — kcore exposes standalone system-scope memory-ordering fences as…", path: "tarwin/decisions/kc/kc-030-kcore-exposes-standalone-system-scope-memory-ordering-9dd1d796")
enum DecisionKC030KcoreExposesStandaloneSystemScopeMemory9DD1D796 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        kcore exposes standalone system-scope memory-ordering fences as `kernelMemoryFenceAcquire`, `kernelMemoryFenceRelease`, `kernelMemoryFenceAcqRel` and `kernelMemoryFenceSeqCst`. They lower directly to compiler atomic fences, are callable in any context, allocate nothing, and are explicitly not MMIO completion, cache-maintenance or TLB-synchronization barriers. `KernelSeqLock.readEnd` uses the public seq-cst fence rather than naming the compiler intrinsic itself.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 8.2 makes atomics part of the kernel standard library but does not state how multiword lock-free state machines order independent atomics. Operations with one atomic publication should use that operation's acquire or release ordering; a fence is needed where no single atomic access carries both directions, most importantly the load/load validation half of a seqlock. Keeping the primitive in kcore prevents architecture packages and lock implementations from bypassing the library boundary with raw compiler intrinsics, while the narrower documentation keeps it from being mistaken for the architected barriers device and translation maintenance still require. Tests: `KCoreTests` seqlock behavior and atomic publication coverage.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2988, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
