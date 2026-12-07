import DocKit

/// DocKit conversion of `LT-063` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "LT-063 — The entitlement page (LibTessera.md section 11.6) is decoded once at first use into…", path: "tarwin/decisions/lt/lt-063-the-entitlement-page-libtessera-md-section-11-6-64ca6c80")
enum DecisionLT063TheEntitlementPageLibtesseraMdSection64CA6C80 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The entitlement page (LibTessera.md section 11.6) is decoded once at first use into `EntitlementSet`, a strict borrowing view: the vector count is bounded by the bytes present at a minimum of sixteen bytes an entry, names must be strictly ascending so no duplicate can shadow another, and every lookup is a binary search over the entry offsets recorded at decode time in storage the caller supplies. Decoding throws `bufferTooSmall` with the needed entry count in detail when that storage is short, and every structural failure is `invalidArgument`. The values stay opaque bytes; the view copies nothing and allocates nothing.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 11.6 fixes the wire shape — a sorted Vector of name and optional value on read-only Memory pages — but not how the no-allocation native backend reads it. Validating the sort order at decode time is required for binary search to be correct, and rejecting duplicates wholesale keeps a malformed page from lending an entitlement one entry grants and another denies; caller-supplied offset storage keeps the decode inside the allocation-forbidden profile while making lookup logarithmic rather than linear in the entries. `UserSideTests.entitlementsAreFoundByName` covers hit and miss lookups, present and absent values, Unicode names, the unsorted page and a surrogate byte sequence refused whole; the `entitlement page parse` benchmark measures parsing at 16, 128 and 1,024 entries and binary-search lookup.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2913, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
