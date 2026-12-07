import DocKit

/// DocKit conversion of `GP-052` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "GP-052 — MmioRange.grantDoorbell in the native kernel is KernelGpuDoorbellContext over…", path: "tarwin/decisions/gp/gp-052-mmiorange-grantdoorbell-in-the-native-kernel-is-8beb9285")
enum DecisionGP052MmiorangeGrantdoorbellInTheNativeKernel8BEB9285 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `MmioRange.grantDoorbell` in the native kernel is `KernelGpuDoorbellContext` over `KernelDoorbellSpace` (`tarwin-gpu/gpu-kernel`), registered as `DoorbellGrantCall(context)`. The call checks, in order: the client name (a `Process`, no right asked, GP-050), the range name (an `MmioRange` with `Map` and `Manage`), then under the device space's lock that the range's slot lease is live (else DeviceLost) and held by the caller (else AccessDenied), that the offset is a whole register page inside the range's aperture (else InvalidArgument), that the page is one the composition's `DoorbellCallMachine.doorbellBacking` reports as designated (else AccessDenied), and that `DoorbellEnforcement.decide` (GP-044) grants it (else Unsupported). A page has one client at a time: a second grant of a granted page answers Busy, and a full grant pool or an address space without memory OutOfMemory. The grant is recorded before the composition's `mapDoorbell` runs and removed if that refuses, all under the device lock that a group's teardown holds, so a revocation meets each grant of its group either mapped or not made. The record holds a reference to the client's `Process` object until the page is unmapped. `revoke(group:)` is called from `GroupTeardown.revokeMaps` and `withdraw(client:)` when a client's address space goes; both unmap through `unmapDoorbell`, keep a grant whose unmapping has not finished and answer false so the caller comes back, and the teardown does not report the step done before then. Records are found through three hashed chains (page, group, client), so no operation walks other slots' or other clients' grants. `DoorbellGrantQuery`'s three fields became public so a context outside `TarwinDevice` can read them.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 22.3 says only designated pages are granted, the range is one page, and the grant is recorded so it is revoked with the driver's slot; it does not say who designates, whether a page may have two clients, what a client's exit does, or which status each refusal has. Designation comes from the composition because it is slot state from enumeration (GP-044, GP-045), never an argument a driver could invent. One client per page keeps a doorbell an unforgeable identity of its queue (Ember.md section 29.4); a grant that outlived its client would leave the page ungrantable and the process object pinned. Holding the device lock across record and mapping is what `KernelDeviceSpace.withBinding` offers `MmioRange.map` for the same ordering. The older `DoorbellResources` path searches its tables and has no native call context; it stays for the hosted tests that use it.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2547, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
