import DocKit

/// DocKit conversion of `AH-017` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AH-017 — Ownership of a host page for section 18.5 is decided by the machine: kernel when the…", path: "tarwin/decisions/ah/ah-017-ownership-of-a-host-page-for-section-18-4d470881")
enum DecisionAH017OwnershipOfAHostPageFor4D470881 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Ownership of a host page for section 18.5 is decided by the machine: `kernel` when the page lies in a range passed to `declareKernelMemory`, else `userOnly` when at least one `HostedAddressSpace` maps it, else `unknown`. The machine keeps the user mappings of every host page (space identity and user address), which `userMappers` and `retirePage` return so the kernel can terminate the processes. An uncorrected error in a `kernel`, `unknown` or unlocated page is a panic.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Containment needs proof that only user mappings hold the page; the hosted port owns the address spaces, so it can give that proof instead of leaving a reverse map to every test. Host memory the kernel uses is ordinary process memory the port cannot classify by itself, hence the declaration.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2025, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
