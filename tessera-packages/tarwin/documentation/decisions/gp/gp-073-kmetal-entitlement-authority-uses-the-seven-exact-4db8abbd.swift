import DocKit

/// DocKit conversion of `GP-073` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "GP-073 — KMetal entitlement authority uses the seven exact spellings of Tarwin.md section 25.4…", path: "tarwin/decisions/gp/gp-073-kmetal-entitlement-authority-uses-the-seven-exact-4db8abbd")
enum DecisionGP073KmetalEntitlementAuthorityUsesTheSeven4DB8ABBD {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        KMetal entitlement authority uses the seven exact spellings of Tarwin.md section 25.4: `tessera.kmetal.render`, `.compute`, `.video-decode`, `.video-encode`, `.protected`, `.low-latency-present` and `.performance`. In a process entitlement word they occupy bits 32 through 38 in that operation order. Canonical signed-note translation maps each exact name independently, while `kmetalEntitlementGranted` accepts only those complete names in both the signed grants and the job ceiling; the namespace prefix, unknown names and longer names grant nothing.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        The owner corrected the GPU driver contract direction: Ember is superseded everywhere, so the entitlement API surface is KMetal too. GPU context creation checks upper entitlement bits while signed notes carried only strings, and without this mapping no correctly signed KMetal operation could ever satisfy a GPU driver. Exact names preserve section 7.1's no-wildcard canonical form, and the upper half keeps kernel object gates distinct from driver policy. `CanonicalEntitlementsTests` covers the complete mapping, profile filtering, exact-name admission, ceiling intersection and malformed or noncanonical notes; `TarwinGPU` context tests cover creation refusal and per-operation grants through the same bits. The same correction renames DeviceKit's KMetal client principal and the GPU conformance identifiers from their Ember spellings. This supersedes GP-062's and GP-069's exceptions that left the entitlement spelling and those identifiers unchanged.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1270, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
