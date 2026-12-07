import DocKit

/// DocKit conversion of `OB-019` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "OB-019 — The debug stub advertises qXfer:features:read only when the verified architecture…", path: "tarwin/decisions/ob/ob-019-the-debug-stub-advertises-qxfer-features-read-only-ee9b4a49")
enum DecisionOB019TheDebugStubAdvertisesQxferFeaturesEE9B4A49 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The debug stub advertises `qXfer:features:read` only when the verified architecture composition supplies the target XML, serves that exact XML in bounded escaped chunks, and handles Z/z breakpoint or watchpoint commands only as atomic composition callbacks while all CPUs are stopped. Unsupported or malformed operations receive the protocol's empty or error reply without changing machine state.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 28.5 requires a GDB remote stub but leaves register-description discovery and breakpoint semantics unspecified. A generic stub cannot invent a register layout or know an architecture's breakpoint encoding; making both composition-supplied prevents mismatched XML, partial target descriptions or half-installed breakpoints while still speaking the LLDB-compatible protocol.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 409, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
