import DocKit

/// DocKit conversion of `ST-080` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "ST-080 — Recursive delete on an A.5 server volume is a kernel-mediated bottom-up walk of the…", path: "tarwin/decisions/st/st-080-recursive-delete-on-an-a-5-server-volume-171646f2")
enum DecisionST080RecursiveDeleteOnAnA5171646F2 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Recursive delete on an A.5 server volume is a kernel-mediated bottom-up walk of the subtree, not a single atomic wire operation: each directory is enumerated at position zero, children are removed before their parent, and a successful removal is retried at the same position because compact positional enumeration shifts the next entry there. The starting Node's Delete and Traverse rights authorize the whole walk; a server error is returned truthfully after any prefix already removed, and a server whose positions leave holes may end with NotEmpty but never false success. Directory depth is bounded at 64 so a malformed server cannot make the kernel walk a cycle forever.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin section 20.5 requires the same Node semantics on server volumes, while Appendix A.5 has only one-name removal and no transaction or stable directory snapshot. Bottom-up mediation implements the capability without inventing a server transaction; because outside writers and server failures are real, non-atomic progress is explicit and errors remain truthful rather than being hidden as absence. Cost is proportional to entries removed and requests made, never volume history. `ServerVolumeCallTests.testChangesGoToTheServer` removes a nested tree through the syscall surface after proving non-recursive removal of a nonempty directory still fails.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1358, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
