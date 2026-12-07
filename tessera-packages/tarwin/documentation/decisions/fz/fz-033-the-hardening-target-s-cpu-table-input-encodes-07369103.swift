import DocKit

/// DocKit conversion of `FZ-033` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "FZ-033 — The hardening target's CPU-table input encodes up to two complete rows in five words…", path: "tarwin/decisions/fz/fz-033-the-hardening-target-s-cpu-table-input-encodes-07369103")
enum DecisionFZ033TheHardeningTargetSCpuTable07369103 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The `hardening` target's CPU-table input encodes up to two complete rows in five words each: a control byte selecting architecture, sibling vulnerability, omitted required identity fields and pinned optional fields; 56 bits of required-mitigation bits in the rest of the first word; then four architecture-neutral identity words. The CPU under test is the same three identity words with an architecture selector. x64 uses the low bytes as model and stepping and one nibble of the fourth word as a range width, aarch64 uses implementer, part and the architectural four-bit variant and revision, and rv64 uses the words whole. The independent oracle evaluates required fields, wildcards, ranges, exact pins, first-match precedence, train equality, row storage and the 64-row capacity directly, then compares the table's model exactly.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 25.8 fixes the table's semantics but not a malformed-input encoding. Two rows are enough for precedence and are the most the harness's small input budget can mutate densely; zero-filled reads still admit shorter inputs as partial rows without trapping. Restricting x64 model and stepping to bytes and Arm variant and revision to their architectural nibbles keeps most mutations inside meaningful boundaries rather than in bits those identities cannot carry. The capacity fill reuses the first row because the property under test is the fixed bound, not 64 distinct patterns; an empty input still proves the same bound with a default row.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2711, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
