import DocKit

/// DocKit conversion of `KC-026` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "KC-026 — Supersedes KC-018 where it refuses every call cycle through other functions. kcore…", path: "tarwin/decisions/kc/kc-026-supersedes-kc-018-where-it-refuses-every-call-da7841e1")
enum DecisionKC026SupersedesKc018WhereItRefusesDA7841E1 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Supersedes KC-018 where it refuses every call cycle through other functions. kcore stack analysis finds the strongly connected components of the call graph (Pearce's one-array form of Tarjan's algorithm, run with an explicit stack inside the existing workspace buffers) and walks them callees first. A component of several functions is accepted only when every member states its activation limit (`KernelStackNode.statesActivationLimit`: a limit above one, or `init(frameBytes:statedActivationLimit:)` for a stated limit of one) and is charged each member's frame times its limit, plus the deepest component it calls; every member reports that depth. A member without a stated limit fails the analysis (`unsupportedIndirectRecursion(node:)`). Direct self-recursion is unchanged. `tarwin-stack-depth-aarch64` passes an `activations` annotation as the stated limit.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 8.1 rule 5 allows recursion "only where a static bound on depth is stated and checked by the stack analysis" and does not restrict it to a function calling itself; refusing all mutual recursion made bounded recursive-descent code impossible to certify. The charge is an upper bound, not the exact maximum KC-018 asked for: no stack can hold more activations of a function than its limit, in whatever order they interleave, so the sum never understates a real stack and the 80% gate stays sound. The analysis stays O(nodes+edges), allocates nothing and does not recurse.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1682, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
