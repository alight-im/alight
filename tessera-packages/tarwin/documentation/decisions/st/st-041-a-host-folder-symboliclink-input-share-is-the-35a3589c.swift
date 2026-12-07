import DocKit

/// DocKit conversion of `ST-041` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "ST-041 — A host-folder symbolicLink input share is the exact byte shape name 0x00 target, with a…", path: "tarwin/decisions/st/st-041-a-host-folder-symboliclink-input-share-is-the-35a3589c")
enum DecisionST041AHostFolderSymboliclinkInputShare35A3589C {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        A host-folder `symbolicLink` input share is the exact byte shape `name 0x00 target`, with a nonempty target of at most 4,096 bytes and no embedded NUL. The server exposes symlinks as metadata-only nodes: lookup, attributes, enumeration, rename, removal and `readLink` operate on the link itself, while data and truncation opens keep `O_NOFOLLOW` and fail rather than following it. A short `readLink` output share is `.noSpace` with no prefix.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Appendix A.5 names symbolic-link operations but does not choose their input payload shape or host-backed confinement rule. Hiding links destroys user data visibility, yet opening them in the server would let host absolute or parent-relative targets escape the picker grant. Treating target bytes as opaque contents matches the kernel capability model: only the confined namespace resolver may interpret them inside the authorized Node. The fixed target cap keeps one request's private staging bounded; because output shares can be smaller than a link, probing one byte beyond the share is necessary to avoid falsely publishing a truncated target as complete.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1648, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
