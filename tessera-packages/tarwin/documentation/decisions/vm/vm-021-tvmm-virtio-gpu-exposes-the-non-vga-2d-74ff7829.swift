import DocKit

/// DocKit conversion of `VM-021` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "VM-021 — tvmm virtio-gpu exposes the non-VGA 2D modern PCI profile: control and cursor queues…", path: "tarwin/decisions/vm/vm-021-tvmm-virtio-gpu-exposes-the-non-vga-2d-74ff7829")
enum DecisionVM021TvmmVirtioGpuExposesTheNon74FF7829 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        tvmm virtio-gpu exposes the non-VGA 2D modern PCI profile: control and cursor queues, at most sixteen static scanout slots, 8,192 image resources, nonzero scanout dimensions of at most 16,384 pixels on a side, unique nonzero host surfaces, zero capsets, and no VIRGL, EDID, resource-UUID, blob or context-init feature. Control commands are contiguous driver-readable bytes followed by device-writable response space; malformed direction ordering, oversize frames and short response shapes break the queue before host effects, while host resource failure is reported in the architectural virtio response. Cursor updates accept only an existing 64×64 image resource, validate scanout and update padding, and MOVE_CURSOR ignores every update-only field as virtio requires. Display-info event bits remain set until one atomic aligned 32-bit `events_clear` write; fragmentary clears are rejected. Image resources are indexed by guest resource identifier, with swap-removal preserving constant-time lookup and destruction as images accumulate.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 24.3 requires virtio-gpu/Venus for Linux and Android guests but does not choose the feature profile, scanout limit or host failure boundary. The 2D profile is the exact transport needed for scanout control; fixed scanout/image/dimension bounds prevent unbounded VMM metadata growth, and unique surfaces make scanout routing unambiguous. Omitting virgl/blob/context features avoids advertising command families whose Venus translation is not yet composed. Static scanout slots keep surface authorization explicit in machine composition. Cursor resources are architecturally normal 64×64 resources, so accepting another size would create a second, non-wire cursor representation. Synchronous resource errors are representable to the driver and therefore are not hidden as queue backpressure; truly malformed descriptor ownership cannot be represented safely and breaks the queue. Atomic event clearing avoids a partially committed clear, and identifier indexing is required by the workspace performance rule because resource lifetime cost may not grow with guest image history.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1217, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
