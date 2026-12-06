import DocKit

/// DocKit conversion of `TJ-007` from the Tessera implementation decision log.
///
/// The markdown source remains canonical until the DocKit pipeline renders this tree end-to-end.
@DocPage(title: "TJ-007 — The swiftq socket lives in the user runtime or state directory, never the temp directory", path: "tarwin/decisions/tj/tj-007-the-swiftq-socket-lives-in-the-user-runtime-e8eaf746")
enum DecisionTJ007TheSwiftqSocketLivesInTheE8EAF746 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The swiftq socket lives in the user runtime or state directory, never the temp directory
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tmp cleaners reap socket files because a socket's mtime does not change as it is used; a reaped socket file silently strands a healthy daemon behind a path no client can connect to. The runtime/state directory is stable, user-owned and not cleaned
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `docs/decisions.md`, line 14, in the Tessera implementation decision log.

        The original markdown row is the canonical source until the DocKit pipeline renders the converted tree end-to-end.
        """#)
    }
}
