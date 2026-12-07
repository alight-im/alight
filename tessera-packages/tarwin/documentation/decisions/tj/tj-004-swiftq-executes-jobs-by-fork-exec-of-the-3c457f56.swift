import DocKit

/// DocKit conversion of `TJ-004` from the Tessera implementation decision log.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "TJ-004 — swiftq executes jobs by fork+exec of the exact submitted argv, never through a shell", path: "tarwin/decisions/tj/tj-004-swiftq-executes-jobs-by-fork-exec-of-the-3c457f56")
enum DecisionTJ004SwiftqExecutesJobsByForkExec3C457F56 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        swiftq executes jobs by fork+exec of the exact submitted argv, never through a shell
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        A shell string re-parse would make quoting part of the wire contract and corrupt commands at the exact boundary the queue exists to make safe; exact argv with the caller's environment and working directory is the only faithful execution. `exec` failure exits 127 as a shell would, so drop-in behavior is preserved even in the failure case
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `docs/decisions.md`, line 11, in the Tessera implementation decision log.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
