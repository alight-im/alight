import DocKit

/// DocKit conversion of `AR-062` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AR-062 — The rv64 supervisor shadow-stack leaf (rvSupervisorShadowStackPage) has accessed and…", path: "tarwin/decisions/ar/ar-062-the-rv64-supervisor-shadow-stack-leaf-afa4cf92")
enum DecisionAR062TheRv64SupervisorShadowStackLeafAFA4CF92 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The rv64 supervisor shadow-stack leaf (`rvSupervisorShadowStackPage`) has accessed and dirty set, like every other kernel leaf (`rvKernelPage`). It was V and W alone, which a hart that updates the bits itself (Svadu with menvcfg.ADUE) accepts and any other hart answers with a store page fault on the first `sspush`; the kernel has no handler that would set the bits on its own shadow stack. Found by `tests/FirmwareIdleProbe`, whose firmware leaves ADUE clear. The user leaf (`rvUserShadowStackPage`) stays without them: user memory is demand-accounted.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 5.2 does not say who sets A and D on kernel mappings; the port publishes kernel leaves complete, and the shadow leaf was the one exception.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2524, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
