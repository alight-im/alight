import DocKit

/// DocKit conversion of `OB-098` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "OB-098 — HostedKernelLog is the hosted machine's fixed-boot kernel-log composition: it allocates…", path: "tarwin/decisions/ob/ob-098-hostedkernellog-is-the-hosted-machine-s-fixed-boot-c406d675")
enum DecisionOB098HostedkernellogIsTheHostedMachineSC406D675 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `HostedKernelLog` is the hosted machine's fixed-boot kernel-log composition: it allocates one page-aligned `KernelLog` storage extent, constructs the log over it with the kernel's boot list, exposes exactly the canonical ring pages for a future logger-service Memory object, and accepts replacement policy only as OB-090's canonical `TKLL` bytes. A malformed list is refused whole and the previous list stays in force; construction, logging, installation and attendance changes allocate nothing after the fixed boot allocation.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 28.1 requires one kernel log ring and log-list control, but tests otherwise assembled storage, filtering and wire parsing separately, leaving alignment, lifetime and atomic replacement as composition-specific duplication. The hosted object is deliberately narrower than `HostedObservation`: it owns no dispatcher, CPU count or trace rings because kernel logging is machine-independent except for the CPU lane already present in each log call. The behavioral test reads the ring through the service-side view, proves disabled entries do not evaluate time or message input, replaces the boot threshold through canonical wire bytes, proves malformed input installs nothing, and confirms invalid ring geometry fails construction.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2902, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
