import DocKit

/// DocKit conversion of `ST-085` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "ST-085 — The A.5 clone request names the destination file in node and the source file in other…", path: "tarwin/decisions/st/st-085-the-a-5-clone-request-names-the-destination-d21f49a2")
enum DecisionST085TheA5CloneRequestNamesD21F49A2 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The A.5 `clone` request names the destination file in `node` and the source file in `other`, with no shares and offset zero: the destination's contents become the source's, as a copy the two files may share beneath the server where the backing filesystem can share one. Both nodes exist and are files. The wire's ring validation treats `clone` like `rename` and `link` in carrying a second node. A server whose backing filesystem cannot clone answers unsupported and the caller copies — the rule File.clone already has. The host-folder server clones by reference with the FICLONE ioctl on Linux, where the backing filesystem either performs it atomically or refuses; on macOS it answers unsupported, because clonefile creates the destination rather than replacing an existing file's contents atomically and no honest host operation has the wire's semantics.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 20.5 requires the same File semantics on server volumes and TRFS clones natively, but the A.5 wire had no operation for it, so every clone on a server volume fell to the unsupported answer even where the backing filesystem could share the copy atomically. The unsupported answer remains correct where sharing is impossible because the specification's caller-copies rule already covers it, which keeps FAT, exFAT and macOS host volumes honest without emulation. `ServerVolumeCallTests.testCloneOnAServerVolume` covers the clone, the copy independence afterwards, the single wire request and the rights refusals; `HostFolderTests.testClone` covers the host server's clone-or-unsupported answer and the directory refusals.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2886, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
