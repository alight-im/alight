import DocKit

/// DocKit conversion of `GP-009` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "GP-009 — A charged device-local allocation binds exactly once to the complete registered…", path: "tarwin/decisions/gp/gp-009-a-charged-device-local-allocation-binds-exactly-once-a21df1f7")
enum DecisionGP009AChargedDeviceLocalAllocationBindsA21DF1F7 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        A charged device-local allocation binds exactly once to the complete registered aperture object backing it before any CPU, GPU or queue translation can use it. The aperture record stores the allocation identity and Memory-object koid, and the allocation stores the physical object base and same koid; same-size substitution, rebinding, cross-device use, an unbound allocation and a bound byte-count mismatch all fail validation. CPU aliases are write/read explicit, never executable, carry a unique monotonic alias ticket, are installed and synchronously unmapped through platform callbacks that consume exactly one alias, and are counted per object and drained before the allocation is unbound; unbinding also requires positive device-reference drain evidence, is required before footprint release, and both binding and CPU aliases block aperture-object unregistration.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        GP-002 established aperture-object validation but left a same-size object substitution hole because translations validated only shape and registration. Tarwin.md section 22 makes allocation lifetime a charged kernel responsibility, so the allocation/physical-object pair needs one exact owner relationship. Callback installation and synchronized teardown preserve the architecture layer's ownership of page tables and TLB invalidation without giving drivers authority over CPU access or physical-page reuse.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1282, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
