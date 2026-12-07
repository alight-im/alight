import DocKit

/// DocKit conversion of `SE-049` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "SE-049 — Protected data other than page tables has a fixed layout of little-endian 64-bit words…", path: "tarwin/decisions/se/se-049-protected-data-other-than-page-tables-has-a-f6c56c6e")
enum DecisionSE049ProtectedDataOtherThanPageTablesF6C56C6E {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Protected data other than page tables has a fixed layout of little-endian 64-bit words, and the gated writer decides each write from the words the protected page holds now (read inside the masked window) and the words to store, never from a caller's description of the change. A code-signing record is eight words (state, source and train; the 32-byte build identifier; the canonical byte count; a generation) and moves only empty → loading → executable, loading or executable → invalid, and any live state → empty; the image a live record names never changes in place, an empty slot keeps its generation, and a reference is slot plus generation. An entitlement record is four words (owner, signed mask, job ceiling, effective mask): the effective mask lies inside signed ∩ ceiling, and a live record keeps its owner and signed mask while ceiling and effective mask only lose bits. The resource directory is a seal word followed by four-word records (object, kind, rights, zero): a record is made only before the seal, one per kind and per object, with rights inside the maximum; afterwards rights only lose bits and a record may be cleared. Words that satisfy no layout rule grant nothing and accept only the clearing write. The word that makes a record live is stored last when a record is made and first when it is cleared. The kind count and maximum rights are parameters of the layout because the security module does not import the object module.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 25.2 puts these records behind the gated writer and section 25.2.1 requires the writer to validate every write against the invariants of the data, but gives page tables as the only worked invariant and defines no record layout. A validation fed by caller-supplied booleans or masks protects nothing against a kernel write primitive that reaches the caller; the stored words are the only input an attacker with that primitive cannot choose. Ordering the stores keeps an interrupted write from granting more than the old or the new record.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2386, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
