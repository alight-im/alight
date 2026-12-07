import DocKit

/// DocKit conversion of `IM-039` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "IM-039 — The composition starts secondary processors (§6.7) after the heap stage, aarch64 first.", path: "tarwin/decisions/im/im-039-the-composition-starts-secondary-processors-6-7-after-f04b56fc")
enum DecisionIM039TheCompositionStartsSecondaryProcessors6F04B56FC {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The composition starts secondary processors (§6.7) after the heap stage, aarch64 first. Its processor table holds 64 processors; a machine whose firmware describes more, describes one without PSCI, offers no SMC PSCI, or does not list the boot processor runs on the boot processor alone. Only the pages of the architecture package's translation-enabling routine are mapped at their physical address (in the lower-half root, executable, never writable) while processors start, and the mapping is removed before the stage is published. A processor firmware accepted that does not report itself online within ten seconds, or whose features or EL2 controls differ from the boot processor's, refuses the boot. Started processors idle with interrupts open until the scheduler is per-processor; rv64 and x64 run on the boot processor alone until their start paths are composed.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §6.7 names the start mechanisms and the order of security features but not a table size, what a partly described machine means, how the first instructions are mapped, or a timeout. Refusing a half-started machine keeps `isOnline` truthful for the panic path (§30.1); a fixed table keeps the stage free of allocation ordering; the identity window is the smallest that lets a processor turn translation on.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2282, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
