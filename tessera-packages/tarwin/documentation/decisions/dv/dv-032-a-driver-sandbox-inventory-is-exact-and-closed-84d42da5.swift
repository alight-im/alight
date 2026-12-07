import DocKit

/// DocKit conversion of `DV-032` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "DV-032 — A driver sandbox inventory is exact and closed: device slots compare node, IOMMU group…", path: "tarwin/decisions/dv/dv-032-a-driver-sandbox-inventory-is-exact-and-closed-84d42da5")
enum DecisionDV032ADriverSandboxInventoryIsExact84D42DA5 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        A driver sandbox inventory is exact and closed: device slots compare node, IOMMU group and slot epoch; consumed family endpoints compare node and family; package resources compare exact opaque paths bounded at 1,024 UTF-8 bytes; and a valid launch has exactly one restart-state region. Network endpoints, presence and broad file-system access have no representable grant. Package-resource paths used through the resource interface are distinct from ambient file-system paths. A shared-model process may add a slot only for a new node and loses that exact epoch plus all endpoints of the node together on unbind. Job memory and thread limits must both be nonzero, equality is within budget, exceeding either restarts the driver, and a zero limit reaching enforcement fails closed as exceeded. On CPUs with MTE, launch requires synchronous memory tagging.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        DeviceKit §18.1 requires least-authority driver sandboxes and restart on job-limit excess but does not define identity comparison, shared-process grant updates, malformed-limit handling or the package-resource boundary. Exact epochs preserve Tarwin §19.6 restart isolation; omitting ambient-authority representations is stronger than filtering after launch. Because the specification does not provide a path grammar or length, exact byte comparison with a fixed small bound prevents normalization escapes and unbounded validation cost while leaving package format policy to TIR.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1140, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
