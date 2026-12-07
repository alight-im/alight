import DocKit

/// DocKit conversion of `UP-016` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "UP-016 — Hypervisor-domain compatibility follows LibTessera §2.5 directly: a declaration is…", path: "tarwin/decisions/up/up-016-hypervisor-domain-compatibility-follows-libtessera-2-5-7bade187")
enum DecisionUP016HypervisorDomainCompatibilityFollowsLibtessera27BADE187 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Hypervisor-domain compatibility follows LibTessera §2.5 directly: a declaration is available when it was introduced no later than the kernel's LibTessera ABI version and is never withdrawn; older info-topic versions keep being served. LibTessera is admitted to issue system calls only when both its train and its system-call table digest equal the kernel's.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §33.5 and §33.2. Comparing the table digest as well as the train label catches a mislabelled or mixed image.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2102, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
