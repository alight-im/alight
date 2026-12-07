import DocKit

/// DocKit conversion of `OB-031` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "OB-031 — PerformanceSession destruction is unconditional kernel authority rather than an…", path: "tarwin/decisions/ob/ob-031-performancesession-destruction-is-unconditional-kernel-2f4b4398")
enum DecisionOB031PerformancesessionDestructionIsUnconditionalKernel2F4B4398 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        PerformanceSession destruction is unconditional kernel authority rather than an owner-checked counter operation. When the object is destroyed, active hardware is disabled/read/released exactly once and the payload is sealed whether the final reference disappeared through the creator or a transferred handle that was never usable for counter operations. There is no public owner-authenticated close operation separate from generic object destruction.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 9.1 ties object lifetime to references rather than to the identity of whichever process dropped the last one, while section 28.3 restricts start/stop/read use to the owner even when a handle is transferred. Reapplying that use restriction at destruction could leave a PMU programmed forever after a transferee closed the last handle, and exposing close as an owner operation would invent a fifth PerformanceSession operation not named by section 28.3. Destruction is already kernel authority, so it must release the hardware resource without widening any user-visible counter access.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 421, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
