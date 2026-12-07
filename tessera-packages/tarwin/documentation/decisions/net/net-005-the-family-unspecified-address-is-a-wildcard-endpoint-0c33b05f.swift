import DocKit

/// DocKit conversion of `NET-005` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "NET-005 — The family unspecified address is a wildcard endpoint binding, never a wire source.", path: "tarwin/decisions/net/net-005-the-family-unspecified-address-is-a-wildcard-endpoint-0c33b05f")
enum DecisionNET005TheFamilyUnspecifiedAddressIsA0C33B05F {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The family unspecified address is a wildcard endpoint binding, never a wire source. It matches every same-family local destination on input, overlaps every same-family same-port ownership claim in both bind directions, and output resolves it against the current interface's assigned valid-and-preferred addresses: loopback for loopback destinations, link-local for link-local destinations, otherwise a non-link-local unicast when one exists. A wildcard or explicitly bound send fails closed when no usable source exists. A TCP connect migrates a wildcard or absent bind into its exact connected tuple, and the endpoint-call composition honors a nonzero bound local port rather than replacing it with an ephemeral scan. Multi-interface route choice and full RFC 6724 destination ordering remain network-service composition.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin §21 and LibTessera §15 require endpoint binds but do not state wildcard-input, wildcard-output or overlap ownership semantics. All-zero is the established unspecified address of each IP family, so treating it as a specific wire address either blackholes output or fails wildcard input. Source selection must use composition's assigned interface inventory rather than traffic-derived facts; the small loopback/link-local ordering captures per-interface necessity while leaving cross-interface policy outside the worker.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1264, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
