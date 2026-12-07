import DocKit

/// DocKit conversion of `IM-049` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "IM-049 — On an architecture without memory tagging the kernel heap's tag platform is the…", path: "tarwin/decisions/im/im-049-on-an-architecture-without-memory-tagging-the-kernel-bcd1e20a")
enum DecisionIM049OnAnArchitectureWithoutMemoryTaggingBCD1E20A {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        On an architecture without memory tagging the kernel heap's tag platform is the composition's two faulting entries, constructed only under the runtime `tagging` condition no such architecture ever sets, so the heap runs the quarantine policy and neither operation is ever reached. The construction exists so the small arena's indirect tag call sites have exactly these targets for the section 8.3 stack check; one that is ever reached means the heap tags memory the processor does not check, which is a kernel fault. This restores the arrangement the aarch64 memory-tagging composition of IM-044 replaced with the architecture port's platform on aarch64 alone, dropping the x64 and rv64 targets and breaking those links.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 14.3 requires a tag platform only where the machine tags memory; section 8.3 requires every indirect call site in the image to have its targets bounded regardless of reachability, and the sites exist in the small arena's code whether or not the platform is ever constructed. Faulting entries keep both true without inventing tag behaviour on hardware that has none.
        """#)

        DocText("Rejected alternatives").docHeading(1).tocID("rejected-alternatives")

        DocMarkdown(#"""
        A literal nil (tried first: the sites then have no nameable target and the link-time check cannot pass); making the memory package's arena generic over the tag platform so a tag-less instantiation carries no indirect sites (rejected here: it is the memory package's structure to choose, and the composition must link against the package as it is).
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2292, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.

        The markdown row has more populated cells than the headed Decision and Reason columns; additional cells are preserved under descriptive headings rather than being compressed away.
        """#)
    }
}
