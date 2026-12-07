import DocKit

/// DocKit conversion of `AA-054` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AA-054 — The linked aarch64 kernel refuses a machine that section 5.1 does not support.…", path: "tarwin/decisions/aa/aa-054-the-linked-aarch64-kernel-refuses-a-machine-that-31fc1056")
enum DecisionAA054TheLinkedAarch64KernelRefusesA31FC1056 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The linked aarch64 kernel refuses a machine that section 5.1 does not support. `processorFeatures()` in `tessera/build/tarwin-kernel/Sources/TarwinKernel/ArchAarch64.swift` folds the running processor into an `ArmProcessorSetFeatures` and returns nil unless `supportsTarwin`; its first caller is `archEnableTranslation`, so the kernel halts in the physical stage, before translation is on.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 5.1: "A system whose CPUs do not all meet the mandatory column is not supported." The package answered the question and nothing asked it. This composition starts no secondary processor, so the boot processor is the whole set; the check is in the one function every user of the identification registers goes through so a later caller cannot read features of a refused processor.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2379, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
