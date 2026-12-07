import DocKit

/// DocKit conversion of `LT-068` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "LT-068 — The process-facing startup helpers are borrowing compositions, not allocating runtime…", path: "tarwin/decisions/lt/lt-068-the-process-facing-startup-helpers-are-borrowing-569bf264")
enum DecisionLT068TheProcessFacingStartupHelpersAre569BF264 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The process-facing startup helpers are borrowing compositions, not allocating runtime conveniences: `startupMessage` is `Channel.read` plus the strict startup parser in the caller's byte and handle storage; `processArguments` discovers its optional launch Memory object's size through the generic `Object.info` record, reads exactly that many bytes into caller storage, and returns a strict `LaunchInfo`-backed `ProcessArguments` view; `entitlementSet` does the same for the entitlement Memory and caller-pinned offset storage. A missing LaunchInfo entry is the canonical empty launch record locally, while a missing Entitlements entry is `notFound`.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        LibTessera.md section 11.4 specifies only the process-arguments behavior and LaunchInfo's optional presence, and section 11.6 specifies the entitlement body's encoding; neither creates an allocation or a second size primitive. The kernel already has exact object typing and byte length in `Object.info`, so the composition adds no kernel mechanism and preserves section 10.8's no-allocation rule. Optional launch state is defined to mean the empty argument vector, whereas an entitlement set is the process's authority record and cannot be silently invented. Tests: `MemoryKernelTests.processArgumentsReadsTheStartupLaunchMemoryThroughTheKernel`, `MemoryKernelTests.entitlementSetReadsTheStartupMemoryThroughTheKernel`, `ChannelKernelTests.theKernelsStartupMessageIsReadFromTheBootstrapChannel`.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2930, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
