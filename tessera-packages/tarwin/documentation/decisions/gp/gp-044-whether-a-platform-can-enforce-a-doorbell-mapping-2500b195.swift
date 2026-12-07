import DocKit

/// DocKit conversion of `GP-044` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "GP-044 — Whether a platform can enforce a doorbell mapping is decided by…", path: "tarwin/decisions/gp/gp-044-whether-a-platform-can-enforce-a-doorbell-mapping-2500b195")
enum DecisionGP044WhetherAPlatformCanEnforceA2500B195 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Whether a platform can enforce a doorbell mapping is decided by `DoorbellEnforcement.decide` from two trusted inputs: what the client's own user translation enforces (reported by the architecture port) and what stands behind the designated page (slot state the device registry derives from enumeration). The client's leaf must be uncached and never executable in every case. Loads are kept out by a store-only leaf where the translation has one the kernel controls; otherwise only by a device model beneath the kernel that receives every access to the page and faults both loads and fetches. Anything else is refused, and a refused decision ends `grantDoorbell` before the mapping hook. The stage-1 user translation of a native process is recorded as having no store-only leaf on aarch64, x64 and rv64, so a doorbell page of ordinary device memory is never granted to a native process and its driver uses mediated queues.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin.md 22.3 requires a write-only, uncached mapping and Ember.md 29.4 has platforms unable to enforce the attributes refuse the grant, but neither says what counts as enforcement. aarch64 access permissions and indirect permission encodings grant stores only with loads, and the permission overlay that could remove loads is written by user code; x64 has no writable-unreadable page and its user protection keys are user-writable; the rv64 W-without-R leaf is reserved or a shadow-stack page ordinary stores cannot write. Treating a readable mapping as acceptable because reads are believed harmless is the substitution 29.4 forbids, so the only positive cases are a real store-only leaf (none today; the input stays so a later translation format needs no new rule) and a trapping device model.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2364, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
