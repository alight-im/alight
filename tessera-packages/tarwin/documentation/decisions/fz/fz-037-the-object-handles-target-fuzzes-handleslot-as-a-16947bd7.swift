import DocKit

/// DocKit conversion of `FZ-037` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "FZ-037 — The object-handles target fuzzes HandleSlot as a normalized operation lattice…", path: "tarwin/decisions/fz/fz-037-the-object-handles-target-fuzzes-handleslot-as-a-16947bd7")
enum DecisionFZ037TheObjectHandlesTargetFuzzesHandleslot16947BD7 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The `object-handles` target fuzzes `HandleSlot` as a normalized operation lattice: installation, naming, checking, revocation and derivation rather than table storage corruption. Inputs select boundary salts and indexes (including the first index outside the 20-bit table), allocated, reserved and unassigned object kinds, zero and extreme koids, rights inside and outside their ceiling, Presence authority, live, empty, zero, stale, bit-corrupted and fabricated handle values, and derivation requests including the RIGHTS_SAME sentinel. An independent model written from section 9.3 computes every name, install verdict, check classification, revocation result and derivation verdict; the implementation must match it exactly and expose exactly the model's generation, koid, rights and kind after every mutation.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 9.3 fixes the handle bit layout and type/rights classification, and section 34.1 makes object and handle lifetime part of negative conformance coverage, but no byte format exists to fuzz directly. Normalizing bytes into meaningful boundary classes reaches generation reuse and rights interactions that random input almost never finds. The slot's public API cannot construct a terminal generation directly, so terminal wrap is judged from the same public transition rule rather than by fabricating private state; everything reachable publicly is exact because a wrong bit is authority confusion, not a crash. Tests `ObjectFuzzTests`; target `tarwin-fuzz --target object-handles`.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2761, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
