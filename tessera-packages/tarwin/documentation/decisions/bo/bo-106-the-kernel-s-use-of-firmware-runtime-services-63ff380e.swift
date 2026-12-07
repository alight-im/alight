import DocKit

/// DocKit conversion of `BO-106` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "BO-106 — The kernel's use of firmware runtime services begins with one total validation of the…", path: "tarwin/decisions/bo/bo-106-the-kernel-s-use-of-firmware-runtime-services-63ff380e")
enum DecisionBO106TheKernelSUseOfFirmware63FF380E {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The kernel's use of firmware runtime services begins with one total validation of the system table and the runtime services table inside the caller's pinned physical window (`admitUEFIRuntimeServices`). Both table envelopes must carry valid signatures, checksums computed with the checksum field zeroed, zero reserved words and header sizes covering every entry point of the interface; the runtime services pointer must be aligned and inside the window, because validation that reads memory the caller never pinned is no validation. Timekeeping, the monotonic count, the variable services and reset are required entry points — a checksum-valid table publishing none is exact terminal evidence (`absentRequiredService`); capsule services are optional. `setVirtualAddressMap` and `convertPointer` are never called: services are invoked at their physical entry points, so firmware requiring virtual-mode runtime services is outside the supported boot population. The boot services pointer is never read: boot services end at the handoff.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 4.2 requires the kernel to use firmware runtime services and section 6.6 ends boot services at the handoff, but neither states how the firmware tables are admitted before use or which services a boot may depend on. Total validation inside the pinned window keeps a malformed or hostile table from becoming instruction or data authority, requiring the time, monotonic-count, variable and reset entry points makes the supported population exact instead of failing at first use, and physical-only invocation avoids the virtual-mode transition the kernel never performs. Tests: `UEFIRuntimeServicesTests`.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 3108, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
