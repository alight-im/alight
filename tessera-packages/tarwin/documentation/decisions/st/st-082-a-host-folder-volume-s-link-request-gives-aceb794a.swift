import DocKit

/// DocKit conversion of `ST-082` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "ST-082 — A host-folder volume's link request gives a regular file a second name inside the…", path: "tarwin/decisions/st/st-082-a-host-folder-volume-s-link-request-gives-aceb794a")
enum DecisionST082AHostFolderVolumeSLinkACEB794A {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        A host-folder volume's `link` request gives a regular file a second name inside the grant: the input share is the new name, `node` is the file and `other` the directory that takes the name, and nothing is returned. The server answers unsupported when its backing filesystem has no hard links, and the link is made with `linkat` beneath the grant root, never by following a symlink. Directories, symbolic links and the granted root itself cannot be linked, and a name collision fails as existing.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Appendix A.5 names a `link` operation and its share directions but not its payload layout or which nodes may be linked. Hard-linking a directory or link would let a tree escape the grant's shape or alias a symlink's identity, so the operation is restricted to regular files, matching the filesystems the server can back. `HostFolderTests.testHardLinkCreatesASecondNameInsideTheGrant` covers creation, shared contents, collision, read-only refusal and confinement.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2883, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
