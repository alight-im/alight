import DocKit

/// DocKit conversion of `MM-107` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "MM-107 — The Uncached syscall policy is accepted only for device MMIO memory, including shared…", path: "tarwin/decisions/mm/mm-107-the-uncached-syscall-policy-is-accepted-only-for-efb8ed38")
enum DecisionMM107TheUncachedSyscallPolicyIsAcceptedEFB8ED38 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The Uncached syscall policy is accepted only for device MMIO memory, including shared views of that backing; ordinary and contiguous RAM are rejected.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        LibTessera restricts Uncached to device memory. DeviceShareable RAM and firmware-table RAM are not device MMIO.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 826, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
