import DocKit

/// DocKit conversion of `OB-049` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "OB-049 — TarwinObserveSites reports the security, memory and hypervisor diagnostics from the…", path: "tarwin/decisions/ob/ob-049-tarwinobservesites-reports-the-security-memory-and-c99a7301")
enum DecisionOB049TarwinobservesitesReportsTheSecurityMemoryAndC99A7301 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `TarwinObserveSites` reports the security, memory and hypervisor diagnostics from the values those packages already return. A page-in that invalidates a sealed image for a failed proof is `TARWIN-S0002` about the process, with the page's index in the image as detail; later page-ins of the already invalid image are not reported again. A mapping request with write and execute together, or a page-table write refused for those rights, is `TARWIN-S0003` about the process with the address as detail. An entitlement a process does not hold, or sealed dynamic code refused for lack of `tessera.tir.dynamic`, is `TARWIN-S0004` about the process with the entitlement's number in the kernel table as detail. A jetsam event whose reason is the footprint limit is `TARWIN-S0010` about the process with its footprint in bytes as detail; a memory-pressure jetsam is not a diagnostic. A hypervisor result of feature-unavailable is `TARWIN-H0001` about the process, with a feature number the site may supply as detail; refusals for missing authority are not. Each adapter answers nothing for any other value, and `KernelLog.report(raised:)` logs only what an adapter produced.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 35 names these codes and their responses, and the responses (refuse, terminate, error) already exist in the detecting packages, none of which depends on the trace package. Reading the diagnostic from the outcome keeps one decision in one place: a site cannot report a refusal it did not make or miss one it did. The detail word is what a reader of the log needs to find the cause (which page, which address, which entitlement, how many bytes); the process KOID is the subject because every one of these is about a process. Reporting the invalidating page-in once keeps a process that keeps faulting on a dead image from flooding the ring.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 439, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
