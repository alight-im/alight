import DocKit

/// DocKit conversion of `LT-066` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "LT-066 — EntitlementSet validates every entitlement name as well-formed UTF-8 while it walks the page.", path: "tarwin/decisions/lt/lt-066-entitlementset-validates-every-entitlement-name-as-well-4e063c45")
enum DecisionLT066EntitlementsetValidatesEveryEntitlementNameAs4E063C45 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `EntitlementSet` validates every entitlement name as well-formed UTF-8 while it walks the page. The optional value remains opaque bytes. No separate size cap is imposed beyond the carrying Memory and the wire reader's structural bounds because section 11.6 specifies page(s) but no fixed byte limit.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Wire format v1 defines the name as a String, and accepting invalid bytes would lend callers a value outside that type. The portable runtime converts names to strings while loading them; the no-allocation native view must prove the same type invariant without copying. `UserSideTests.entitlementsAreFoundByName` now proves a Unicode name is accepted and a surrogate byte sequence is refused whole, while the benchmark measures parsing at 16, 128 and 1,024 entries as well as binary-search lookup.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2924, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
