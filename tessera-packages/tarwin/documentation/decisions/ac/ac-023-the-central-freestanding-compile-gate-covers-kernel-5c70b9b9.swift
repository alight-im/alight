import DocKit

/// DocKit conversion of `AC-023` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AC-023 — The central freestanding compile gate covers kernel syscall-provider modules…", path: "tarwin/decisions/ac/ac-023-the-central-freestanding-compile-gate-covers-kernel-5c70b9b9")
enum DecisionAC023TheCentralFreestandingCompileGateCovers5C70B9B9 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The central freestanding compile gate covers kernel syscall-provider modules (`TarwinObjectCalls`, `TarwinSyncCalls`, `TarwinKernelCalls`, `TarwinChannelCalls`), kernel random modules (`TarwinRandomCore`, `TarwinKernelRandom`, `TarwinProcessKeys`, `TarwinRandomCalls`) and `TarwinProbeSecurity` in dependency order. The compile uses the Volatile experimental feature because kernel-resident key erasure and MMIO-boundary code legitimately imports `_Volatile`; host/user DeviceKit, evidence probes, task transport and driver-service modules remain outside the kernel-module catalog.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Sections 8.1 and 8.2 make Embedded Swift, strict concurrency and no implicit allocation mandatory for kernel code, while section 34 makes build-profile refusal part of conformance, but the specification does not enumerate SwiftPM module ownership. Leaving syscall providers, randomness and probe signature verification outside the central gate would let kernel-boundary code regress into allocating host Swift even though each subsystem is normative. Explicit catalog membership keeps the border deliberate rather than inferring kernel residency from package location alone.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1669, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
