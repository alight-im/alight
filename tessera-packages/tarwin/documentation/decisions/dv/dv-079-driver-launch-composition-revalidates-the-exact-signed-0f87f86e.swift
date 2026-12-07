import DocKit

/// DocKit conversion of `DV-079` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "DV-079 — Driver launch composition revalidates the exact signed driver package and Driver API…", path: "tarwin/decisions/dv/dv-079-driver-launch-composition-revalidates-the-exact-signed-0f87f86e")
enum DecisionDV079DriverLaunchCompositionRevalidatesTheExact0F87F86E {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Driver launch composition revalidates the exact signed driver package and Driver API window at the point manifest facts become authority, then validates the complete inventory before mutating process membership. A hardware node requires its exact slot lease and a software node carries none. Every consumed endpoint is per bound consumer node, belongs to a manifest-declared `uses` family, and every declared used family has at least one initial endpoint. Package-resource authority is exactly the package's declared firmware paths, not a separate ambient file list. A first launch carries the executable, nonzero job limits, one restart-state region, QoS/deadline policy and validated sandbox; attaching another node to an existing shared process carries only that node's slot and endpoint grants, never a second restart-state region or job. If binding consistency fails after mutation, the new membership is rolled back.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        DeviceKit §8.1 requires job creation, launch and bootstrap grants but does not define how the manifest, process model, sandbox and endpoint inventory compose into one atomic decision, nor the cardinality or ownership of consumed endpoints. Validating before mutation prevents a partially launched authority inventory; treating endpoint grants as consumer-node authority preserves §8.6's per-node revocation even when two served devices reach the same provider. Deriving package resources only from declared firmware follows §18.1's exact authority list and avoids inventing broader file access. The shell still owns Launcher effects, bootstrap transport, endpoint target selection and unbinding if a later external launch effect fails.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1803, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
