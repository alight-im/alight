import DocKit

/// DocKit conversion of `GP-021` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "GP-021 — Sparse resources have one caller-owned record per fixed-size region.", path: "tarwin/decisions/gp/gp-021-sparse-resources-have-one-caller-owned-record-per-46ca7c5b")
enum DecisionGP021SparseResourcesHaveOneCallerOwned46CA7C5B {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Sparse resources have one caller-owned record per fixed-size region. `GpuSparseResidency` direct-indexes those records, keeps live records on an intrusive list for drain, composes the exact live context proof and current operation-class entitlement intersection on every bind, validates the charged process allocation plus exact system Memory/DmaBuffer/IOMMU/device direction or device-local aperture object composition, and checks region extent and backing alignment at the backing base plus allocation offset (for system memory, both the Memory-object offset and DMA I/O address). Binding publishes kernel evidence only after a driver/platform atomic-install callback succeeds; unbinding removes evidence only after a callback proves execution drain and device/IOMMU invalidation. Rebinding requires that explicit successful unbind first. Unbacked writes fault; unbacked reads fault unless the trusted geometry negotiated family zero-fill reads.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Ember.md section 10 requires fixed-size sparse binding atomic with respect to device execution, exact unbacked behavior and no physical-page reuse while stale device or IOMMU translations remain, but does not define the kernel representation or where hardware atomicity enters. Direct indexing is constant-time because region numbers are already trusted fixed geometry; the live list keeps teardown proportional to affected regions rather than capacity. A two-step unbind/rebind rule is the fail-closed interpretation of atomic replacement: it never mixes old and new backing in one region during uncertain invalidation. The callback boundary is necessary because portable kernel code cannot program family page tables or know device execution order, while withholding kernel evidence until success still makes failed installation or invalidation visible to lifetime validation instead of authorizing backing reuse.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1294, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
