import DocKit

/// DocKit conversion of `NET-081` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "NET-081 — A receive operation's snapshot of pinned writable spans is NetScatter…", path: "tarwin/decisions/net/net-081-a-receive-operation-s-snapshot-of-pinned-writable-34d7c3f9")
enum DecisionNET081AReceiveOperationSSnapshotOf34D7C3F9 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        A receive operation's snapshot of pinned writable spans is `NetScatter` (`tarwin-net/Sources/TarwinNet/NetBuffers.swift`, compiled by `check-kernel-profile.sh`): the spans' base addresses and lengths are words the owner supplies, sized by `storageWords(spans:)` and formatted whole, with a byte capacity that overflow refuses at the span's admission. The spans are immutable once added; consumption is a cursor in the handle value, so a copy of a `NetScatter` is an independent reader of the same spans. Empty spans are kept and skipped over exactly as zero-length vectors of a submission are, and a copy beyond the spans' capacity traps rather than writing past them. `storePeer` writes the 32-byte LibTessera §15.2 peer record from an inline `NetAddress`. `NetScatterStore` in `LegacyArrayForms.swift` is the hosted owner that sizes the words once from the submission's vectors — a vector count never grows — beside the array forms of the IPv4-mapped address spellings and the record writer; a kernel composition sizes the storage once and uses the scatter directly. `tests/TarwinNetTests/NetBuffers.swift` checks fills across span boundaries, empty-span skipping, cursor resumption and independence, admission and storage validation, and the peer record's wire fields including the link-local interface.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin §21.2 requires receives to fill buffers registered in advance without copying, and the kernel profile (AC-008, NET-036) allows no array. The scatter held its spans in a Swift array, so every receive operation allocated one at submission; the mapped-address helpers and the record writer took and returned arrays on the same path. Exact capacity is sufficient because a submission's vectors are fixed when the kernel validates them.
        """#)

        DocText("Rejected alternatives").docHeading(1).tocID("rejected-alternatives")

        DocMarkdown(#"""
        Keep the array (not expressible in the profile). Copy the spans into one contiguous pinned region (a second copy of every byte, against §21.2). Cap the vectors and hold them inline (the cap is the caller's limit, not the structure's, and inline storage would multiply it by every operation). Leave the cursor in storage (copies of the handle would share one fill position, which the receive paths do not mean: each completion fills the spans once, independently of any other reader).
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1984, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.

        The markdown row has more populated cells than the headed Decision and Reason columns; additional cells are preserved under descriptive headings rather than being compressed away.
        """#)
    }
}
