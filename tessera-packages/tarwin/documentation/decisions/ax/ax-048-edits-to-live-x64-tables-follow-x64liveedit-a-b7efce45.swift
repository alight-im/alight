import DocKit

/// DocKit conversion of `AX-048` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AX-048 — Edits to live x64 tables follow x64LiveEdit: a not-present entry is stored directly…", path: "tarwin/decisions/ax/ax-048-edits-to-live-x64-tables-follow-x64liveedit-a-b7efce45")
enum DecisionAX048EditsToLiveX64TablesFollowB7EFCE45 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Edits to live x64 tables follow `x64LiveEdit`: a not-present entry is stored directly (the CPU caches no not-present entry); a leaf whose frame, global bit, cache type and size are unchanged is stored and then invalidated; removing an entry is store then invalidate; any other change (another frame, leaf to table, table to anything) is break-before-make: store not-present, invalidate, store the new entry. Removing or replacing a table invalidates every 4 KiB page beneath it without the final-translation-only restriction so paging-structure caches go too. An invalidation of more than 512 pages becomes a flush of the address space, or of everything when the entry was global. `X64LiveEditSequence` yields the steps in order.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 13 requires live table edits and section 18.3 names the invalidation instructions, but x64 has no architectural break-before-make rule to cite. Two CPUs holding different frames for one address, or a stale paging-structure cache entry pointing into a freed table, are the failures; these orders exclude both. 512 is one table's worth of entries, past which one flush costs less than the loop.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2370, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
