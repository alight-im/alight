import DocKit

/// DocKit conversion of `EX-171` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "EX-171 — System.info (TarwinCall.systemInfo, LibTessera 20.3) runs over the native call context…", path: "tarwin/decisions/ex/ex-171-system-info-tarwincall-systeminfo-libtessera-20-3-runs-e49d7d09")
enum DecisionEX171SystemInfoTarwincallSysteminfoLibtessera20E49D7D09 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `System.info` (`TarwinCall.systemInfo`, LibTessera 20.3) runs over the native call context: `KernelTaskContext` conforms to `SystemInfoContext` over a `SystemInfoMachine` (`providers/Sources/TarwinCallKernel/SystemInfo.swift`). The five topics that are the same for every process (Version, Machine, Backend, Device, Limits) are written once at boot by `PublishedSystemInfo.init` into one pinned page, in their v1 wire layout, one after another in topic order with every unnamed byte zero; nothing writes the page afterwards, so a call copies one topic with no lock. Backend is always Native with `KERNEL_RIGHTS` set, at the kernel version the composition gives. Session is not in the page: it is the calling process's `ProcessIdentity` (appId, isMain), its koid and its job's koid.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        LibTessera 20.3 says the structs come from a "shared read-only page mapped at init" but not its layout or who fills it; one page for all processes cannot hold Session, which differs per process. Topic order at the topics' own sizes needs no table beside `systemInfoTopicSize`, and a page that is never rewritten can be mapped read-only into a process as it is. Tarwin section 9.2 makes rights kernel-enforced, so the capability bit is not a choice of the composition. A read costs one copy of at most 96 bytes however many processes exist (`SystemInfoBenchmarks`).
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 961, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
