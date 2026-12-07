import DocKit

/// DocKit conversion of `LT-046` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "LT-046 — The Random row is tested on the kernel's generator…", path: "tarwin/decisions/lt/lt-046-the-random-row-is-tested-on-the-kernel-d77e0af5")
enum DecisionLT046TheRandomRowIsTestedOnD77E0AF5 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The Random row is tested on the kernel's generator (`libtessera/Tests/LibTesseraNativeTests/RandomKernelTests.swift`): `ThreadRandom` over `GenerationPage` enters through `dispatchCall` into `RandomCalls` (`tarwin-security/random`), whose context draws each seed from a `KernelRandom`. The test is the machine and the rest of the kernel half: it gives the generator its boot seed and each hardware sample, says which generation the platform reports, and writes the generation page when that changes. Two kernels built from the same seed and sample, driven the same way, stand for a snapshot and its copy.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 31 says per-thread generators are seeded from the kernel's generator and reseeded on a generation change, and section 10.4 that the page reports it; no kernel composition conforms to `KernelRandomCallContext` or writes the page of LT-031 yet, so the test supplies exactly those two parts and nothing of the generator or the call. A thread's state cannot be copied, so a snapshot is shown by two machines in the same state rather than by copying one.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2218, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
