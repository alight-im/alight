import DocKit

/// DocKit conversion of `IP-028` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "IP-028 — TimerTable embeds exact-KOID object chains, a registration free list and a binary…", path: "tarwin/decisions/ip/ip-028-timertable-embeds-exact-koid-object-chains-a-registration-cc14d25a")
enum DecisionIP028TimertableEmbedsExactKoidObjectChainsCC14D25A {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `TimerTable` embeds exact-KOID object chains, a registration free list and a binary deadline heap in its fixed timer slots. Bucket heads and heap-array metadata are independent of the object payload stored at the same physical index; disarm removes the heap element before slot reuse, and periodic firing removes then reinserts its advanced deadline. `fireDue` checks the heap root and processes each timer armed at entry at most once.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Timer fire evaluation is on every clock turn that can complete port-ring work. Scanning the timer slab made each not-yet-due turn cost more as unrelated timers were created, violating the repository cost-shape rule even though the table is bounded. Exact KOIDs are kernel-controlled as in IP-027, and immutable deadlines make insertion/removal the only heap maintenance points; the one-entry-per-turn bound also prevents a saturated `UInt64.max` periodic deadline from looping forever.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1405, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
