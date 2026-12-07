import DocKit

/// DocKit conversion of `FZ-013` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "FZ-013 — The probe verifier harness judges each term of a graph by its own reading of section…", path: "tarwin/decisions/fz/fz-013-the-probe-verifier-harness-judges-each-term-of-7721877d")
enum DecisionFZ013TheProbeVerifierHarnessJudgesEach7721877D {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The probe verifier harness judges each term of a graph by its own reading of section 27.2 and table 27.3, and holds the verifier to two sides. Accepting a graph that holds a forbidden construct, a loop without a proven bound, an edge that is not to an earlier term, a context read outside the hook's lanes, a direct access outside a declared array or per-CPU map, a helper on a map of another kind, or an effect the hook lacks is a failure, as is a worst case other than: one per leaf, the sum for a sequence, one plus the larger arm for a choice, one plus the callee for a call, one plus (body plus one) times the bound for a counted loop. Refusing is a failure only when every term is plainly inside the profile; shapes the specification does not settle (a context read that is not one whole lane, a zero-width or zero-bound access) may be refused or accepted. The verification artifact must have exactly one spelling per graph.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 27.2 lists what must be refused and section 34.1 asks for positive and negative verifier cases, but neither fixes the cost of a construct or the artifact encoding; the cost rule is the one `tarwin-probe` publishes, restated independently with checked arithmetic.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2415, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
