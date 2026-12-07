import DocKit

/// DocKit conversion of `FZ-029` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "FZ-029 — The tvmm-iommu target plays the guest of one VirtioIOMMU function behind…", path: "tarwin/decisions/fz/fz-029-the-tvmm-iommu-target-plays-the-guest-of-cdae2bb1")
enum DecisionFZ029TheTvmmIommuTargetPlaysTheCDAE2BB1 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The `tvmm-iommu` target plays the guest of one `VirtioIOMMU` function behind `VirtioPCIBridge` and is itself the `IommuHost`: guest memory, the endpoints with their reserved ranges and device windows, the pins, the interrupt lines, and the host IOMMU, which judges every snapshot `installTranslations` is given against the machine's composition alone, whatever the guest asked. Beside it a reference written from Virtio 1.3 section 5.13 (`IommuReference.swift`) says what each request is owed, and after every operation the installed snapshot must equal what the requests answered with success add up to. Five choices: (1) a status is asserted only where the standard fixes it with MUST and the request has that one defect (unknown endpoint NOENT, a set reserved field or unknown flag INVAL, DETACH of an unknown endpoint NOENT); every other refusal is checked as a nonzero status of the defined range. (2) Where the standard is silent the reference accepts either answer but still applies the stated effect on success: reserved bytes set in DETACH and an UNMAP reaching outside the input range; a MAP whose only flag is MMIO is taken as sound, since the standard requires no other flag beside it. (3) A sound request may be refused only when the host IOMMU refused the snapshot during that request. (4) An endpoint joins a domain only when its reserved ranges and windows equal those of the endpoints in it, and an endpoint whose composition is incoherent (overlapping ranges, two MSI doorbells, more ranges than a probe answer holds, a window over guest memory or off a page) attaches to nothing, as VM-022 composes domains from the machine, never from the guest. (5) A request left unserved (device not ready, bus mastering off) stays on the queue; the harness puts nothing more on that queue until a reset, since a request served later would be judged against a state it was not written for. Readiness for guest memory access is the transport's own (`ready()`), the rule every other tvmm path applies.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Sections 24.3 and 25.2 make the guest untrusted, and the translations this device installs are what keeps a passed-through endpoint out of the VMM's and other guests' memory: the property that matters is on the host IOMMU's side, so it is judged there, from the composition, where no bookkeeping of the device can excuse it. Asserting statuses beyond the MUSTs would restate choices of the package under test (tests `TvmmIommuFuzzTests`; `tarwin-fuzz --target tvmm-iommu`, in `--benchmark`). It found that a host fault is delivered to a driver that is not ready (README, open findings).
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2677, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
