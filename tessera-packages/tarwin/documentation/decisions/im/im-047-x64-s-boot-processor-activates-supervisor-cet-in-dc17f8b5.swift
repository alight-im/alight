import DocKit

/// DocKit conversion of `IM-047` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "IM-047 — x64's boot processor activates supervisor CET in bootstrapOnPlacedStack, the first…", path: "tarwin/decisions/im/im-047-x64-s-boot-processor-activates-supervisor-cet-in-dc17f8b5")
enum DecisionIM047X64SBootProcessorActivatesSupervisorDC17F8B5 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        x64's boot processor activates supervisor CET in `bootstrapOnPlacedStack`, the first never-returning frame after the memory stage: CPUID CET shadow-stack and indirect-branch-tracking evidence is mandatory, CR4.CET is set with the other required controls, and IA32_S_CET is activated by calling the architecture entry primitive directly with the top word of the first thread's dynamically mapped shadow storage as its restore-token location; the validating Boolean wrapper is not used because it would itself need a pre-activation return edge the new shadow stack cannot contain. A first inactive x64 context stores its token two words below shadow end, reads the thread-entry continuation the ordinary-stack context initializer wrote at stack top minus one word, and writes both shadow words with WRSS. The already-running boot idle context is initialized without a token because its shadow stack is active and its frames occupy that end; the first switch away saves its true token before it can be restored. aarch64 and rv64 use the ordinary initializer for that context because their current boot paths do not make the first thread's dynamic storage active before initialization. User-entry PL0 token publication is not composed with this change because no x64 user transition exists yet.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §8.3, §5.1 and §25.2 require supervisor shadow stacks and indirect tracking on x64, but do not say which frame can activate CET when activation discards all older return edges, nor how to initialize an inactive context through memory ordinary stores cannot write. The direct never-returning frame is the only frame whose missing pre-activation return edge is never needed. Initializing inactive memory with WRSS keeps the leaf exclusive; treating the running idle context as suspended before it has suspended would overwrite live return state or invent a token it does not have.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2290, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
