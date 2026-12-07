import DocKit

/// DocKit conversion of `LT-054` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "LT-054 — The target probe publishes the system-information page immediately after the generation page.", path: "tarwin/decisions/lt/lt-054-the-target-probe-publishes-the-system-information-page-49b3a56f")
enum DecisionLT054TheTargetProbePublishesTheSystem49B3A56F {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The target probe publishes the system-information page immediately after the generation page. Its kernel half writes the machine-wide topics with the production `PublishedSystemInfo`, appends the probe process's actual Session record, and copies the page into the process through the unprivileged accessors; the process reads Version, Machine, Backend and Session without entering the kernel and compares the session's process and job identifiers with the object identifiers its handles name.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        LibTessera section 20.3 makes `System.info` a shared-page read, but LT-047's placement does not say how target evidence publishes the page in the probe's memory-manager-less composition. Using the kernel's own writer exercises the production wire layout rather than a second test encoder, while copying the finished page is the probe composition's stand-in for the read-only mapping a memory manager will make. Session identifiers are kernel-assigned object identities, so comparing them with the handle table tests the relationship instead of hard-coding a koid.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2226, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
