import DocKit

/// DocKit conversion of `AH-007` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AH-007 — Hosted kernel stacks are mapped larger than the section 8.3 sizes (default 512 KiB…", path: "tarwin/decisions/ah/ah-007-hosted-kernel-stacks-are-mapped-larger-than-the-6883c3ff")
enum DecisionAH007HostedKernelStacksAreMappedLarger6883C3FF {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Hosted kernel stacks are mapped larger than the section 8.3 sizes (default 512 KiB, never smaller than the section 8.3 size) with one inaccessible guard page immediately below; `kernelStackBytes` reports the section 8.3 size and `highWaterBytes`/`withinDepthRule(of:)` measure depth against a budget. Shadow stacks, memory tagging and control-flow enforcement are reported as not offered by `HostedProcessorFeatures`.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Unoptimised host frames and the host thread library's use of the stack do not fit 24 or 32 KiB. The host gives the port no shadow stack to own; rule 5 of section 1.4 and TarwinHosted section 7 say such features are not offered rather than weakened.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2015, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
