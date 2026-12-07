import DocKit

/// DocKit conversion of `SE-013` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "SE-013 — Canonical entitlement arrays are indexed once after RFC 8785 validation, with ordering…", path: "tarwin/decisions/se/se-013-canonical-entitlement-arrays-are-indexed-once-after-rfc-5e6fe106")
enum DecisionSE013CanonicalEntitlementArraysAreIndexedOnce5E6FE106 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Canonical entitlement arrays are indexed once after RFC 8785 validation, with ordering and membership compared by decoded string bytes. Kernel entitlement masks map exactly the fixed section 25.4 names; `tessera.ember.*` denotes individually named entitlements queried exactly, never a wildcard grant, and both the signed image set and job ceiling must contain the queried name.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 25.4 names kernel-enforced entitlements and the Ember query boundary but does not define how note 3's canonical JSON becomes kernel authority. One shared canonical index prevents loader admission and runtime queries from diverging, exact fixed-name mapping avoids inventing grants, and binary-search membership keeps a query bounded as policy history grows.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 511, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
