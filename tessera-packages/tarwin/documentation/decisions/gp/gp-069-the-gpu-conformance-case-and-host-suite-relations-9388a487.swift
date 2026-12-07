import DocKit

/// DocKit conversion of `GP-069` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "GP-069 — The GPU conformance case and host-suite relations named device.ember-paravirtual-gpu…", path: "tarwin/decisions/gp/gp-069-the-gpu-conformance-case-and-host-suite-relations-9388a487")
enum DecisionGP069TheGpuConformanceCaseAndHost9388A487 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The GPU conformance case and host-suite relations named `device.ember-paravirtual-gpu` are renamed `device.kmetal-paravirtual-gpu`; the guest case, `check-gpu-guest.sh`, the acceptance catalog and ledger, and the KMetal driver documentation use the new name. The signed-note entitlement prefix `tessera.ember.*` is unchanged, and the TVMM case names remain their owner's wire and ledger names.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        TW-050 and the repeated owner direction make KMetal the GPU API and driver contract; the conformance case is the W4 exit's API-facing name, not a signed-note entitlement or a TVMM compatibility identifier. GP-062 kept every conformance identifier unchanged while the API surface was renamed because their ownership was unresolved; the GPU suite's own case is part of this package's conformance surface and no external wire format consumes it, so keeping the superseded API name there would misstate what the W4 exit proves. The narrower rename leaves the names GP-062 identified as externally owned exactly as they are.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2723, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
