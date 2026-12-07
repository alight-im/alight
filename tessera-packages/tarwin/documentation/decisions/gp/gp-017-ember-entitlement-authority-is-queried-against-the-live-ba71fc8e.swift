import DocKit

/// DocKit conversion of `GP-017` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "GP-017 — Ember entitlement authority is queried against the live process and job tree at every…", path: "tarwin/decisions/gp/gp-017-ember-entitlement-authority-is-queried-against-the-live-ba71fc8e")
enum DecisionGP017EmberEntitlementAuthorityIsQueriedAgainstBA71FC8E {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Ember entitlement authority is queried against the live process and job tree at every use, not captured in a context or resource proof. `GpuContextRegistry.proof` requires the exact `ProcessExecution` and `JobTree`, re-checks liveness and the current executable/job intersection for the required operation class, and returns the current effective mask. Resource creation, resource command proof and user-queue pair publication repeat that query for the exact operation mask even when they receive a valid context proof. Scanout is render-class usage, while a video-reference command proof names decode or encode exactly and must find that class in both the admitted object mask and current entitlements.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Ember.md section 32 requires denial whenever the kernel entitlement query denies the operation class, even if the client already holds local object IDs or mappings. Tarwin job ceilings can tighten after context creation, so a creation-time effective mask or copied proof cannot be continuing authority. The specification does not define a job-policy epoch; requiring the live process/tree in each composition operation is the fail-closed boundary available without scanning or mutating unrelated contexts. Scanout presents to the minimum GUI operation class, and decode/encode are separate entitlements, so neither may borrow the other's authority.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1290, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
