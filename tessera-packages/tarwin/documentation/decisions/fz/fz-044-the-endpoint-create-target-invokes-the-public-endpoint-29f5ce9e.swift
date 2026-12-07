import DocKit

/// DocKit conversion of `FZ-044` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "FZ-044 — The endpoint-create target invokes the public endpoint-call provider once per input…", path: "tarwin/decisions/fz/fz-044-the-endpoint-create-target-invokes-the-public-endpoint-29f5ce9e")
enum DecisionFZ044TheEndpointCreateTargetInvokesThe29F5CE9E {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The `endpoint-create` target invokes the public endpoint-call provider once per input through a composition context that records every mint, handle pin, user-memory access and completion post. Family, protocol, option and entitlement words are either raw 64-bit input or boundary-shaped values. The oracle fixes the validation order — malformed arguments, then entitlement kind, then object-table quota — and verifies that success installs exactly the supplied family, protocol, dual-stack and background state while every refusal is side-effect free.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Sections 10.3, 15.1 and 34.1 require exact syscall argument validation and negative coverage, but do not state this provider's error ordering as a single decision table. Validation before entitlement use is necessary because malformed input must not become a probe of authority; minting after both checks is the only ordering that leaves a refused call without object or network state. The input is one create call rather than a script because later endpoint operations require a real handle-table lattice; those belong to their own targets. Tests `EndpointCreateFuzzTests`; target `tarwin-fuzz --target endpoint-create`.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2892, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
