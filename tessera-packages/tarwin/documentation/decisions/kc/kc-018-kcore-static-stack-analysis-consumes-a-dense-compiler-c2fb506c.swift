import DocKit

/// DocKit conversion of `KC-018` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "KC-018 — kcore static stack analysis consumes a dense compiler call graph in caller-pinned fixed storage.", path: "tarwin/decisions/kc/kc-018-kcore-static-stack-analysis-consumes-a-dense-compiler-c2fb506c")
enum DecisionKC018KcoreStaticStackAnalysisConsumesAC2FB506C {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        kcore static stack analysis consumes a dense compiler call graph in caller-pinned fixed storage. Nodes carry worst activation-frame bytes and an activation limit whose default is one; direct self-recursion is accepted only with a limit greater than one and is costed as that many whole worst-case activations before its deepest acyclic continuation. Non-self cycles are build-invalid even when limits are present, because independent per-function limits do not determine one exact maximum for arbitrary mutual recursion. The analysis builds a compact adjacency and runs one topological longest-path walk in O(nodes+edges), returning exact per-node depths through the workspace and failing closed on malformed indexes, missing bounds, indirect cycles or depth overflow.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 8.3 requires the build to compute maximum stack depth and reject paths above 80% of a stack, but does not define the representation or recursion rule. Kernel compilation must never allocate implicitly inside the analyzer or recursively mirror the graph it analyzes. Direct self-recursion has an exact finite expansion under a total-activation limit; approximating arbitrary mutual recursion could certify a cycle whose actual deepest interleaving was missed, so rejection is the correct fail-closed boundary until the compiler supplies a richer exact recursion contract. The linear adjacency walk keeps build cost proportional to the graph rather than to paths, which can be exponential.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1674, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
