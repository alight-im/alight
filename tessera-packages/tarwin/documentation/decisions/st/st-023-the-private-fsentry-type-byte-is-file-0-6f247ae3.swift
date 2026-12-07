import DocKit

/// DocKit conversion of `ST-023` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "ST-023 — The private FsEntry type byte is file 0, directory 1 or symbolic link 2.", path: "tarwin/decisions/st/st-023-the-private-fsentry-type-byte-is-file-0-6f247ae3")
enum DecisionST023ThePrivateFsentryTypeByteIs6F247AE3 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The private `FsEntry` type byte is file 0, directory 1 or symbolic link 2. Read-only `readLink` returns the exact target bytes of a symbolic-link node and `notFound` for every non-link node. Ustar type-2 entries are links: their size must be zero, their linkname field must be one nonempty NUL-terminated byte string bounded by the format's 100-byte field, and the bytes are not interpreted as UTF-8, a host path or an authority grant. FAT and exFAT use the default no-link implementation.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Appendix A.5 names `readLink` but does not define target encoding, node-type metadata or format-specific behavior. A small type byte is required because otherwise the kernel cannot know which non-directory object may be a link. POSIX tar stores link targets as bytes, not necessarily UTF-8 text; copying them exactly preserves the immutable archive without extraction or path interpretation. Capability-safe resolution belongs to the kernel namespace layer, while a read-only server only reports volume contents. Keeping targets in the mount-time node index makes the operation bounded and independent of archive history.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1381, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
