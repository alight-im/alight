import DocKit

/// Conceptual contract of hosted protected-memory validation: the primary
/// read-only-pages/per-CPU-alias mechanism and the keyed form both drive
/// tarwin-security's production protected-data object.
@DocPage(title: "Hosted protected-memory validation", path: "tarwin/arch-hosted/protected-memory")
enum HostedProtectedMemoryValidation {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText(#"""
        Tarwin's protected data is not merely memory the kernel promises not to write. Section 25.2 gives it a hardware boundary: the table pages are read-only for their whole life, and a store becomes possible only through the mechanism section 25.2.1 names — a per-CPU writable alias of one page, a permission overlay, or a protection key. A mocked page array can prove table arithmetic, but it cannot prove that the architecture port really makes an interrupt-unmasked open impossible, keeps one CPU's alias from helping another, or closes the writable path after the gated writer finishes. `TarwinArchHostedSecurity` therefore runs the production `KernelProtectedData` over real hosted memory mechanisms.
        """#)

        DocText("The alias form is the primary contract").docHeading(1).tocID("alias-primary-contract")

        DocText(#"""
        `HostedAliasProtectedData` uses `HostedProtectedMemory`: host pages mapped read-only for their whole life, with one fixed per-CPU window that becomes a writable alias of exactly one protected page between open and close. The port opens only on the calling virtual CPU while ordinary interrupts are masked, records which page that CPU opened, and accepts stores only inside that page. A direct store through the memory object is refused while no alias is open; a store to another page is refused even while one is open; a second open on the same CPU is refused; and another CPU receives no authority from the first CPU's open window.
        """#)

        DocText(#"""
        The port's per-CPU occupancy word is bookkeeping rather than authority. The memory itself performs the hardware checks, while the occupancy word lets `settleOpenFailure` distinguish a refusal that changed nothing from an alias belonging to an outer write. That distinction matters because the kernel's failed-open rule is exact: an outer alias must never be closed by a nested failure, while an uncertain writable mapping is fatal protected-data evidence rather than a retryable state.
        """#)

        DocText("The keyed form validates the other implementation shape").docHeading(1).tocID("keyed-form")

        DocText(#"""
        Where the machine has protection keys, `HostedKeyedProtectedData` runs the same `KernelProtectedData` over pages mapped once under a key. Opening the key is the writable-alias operation, and a wild store is a counted protection-key fault that changes nothing. The two hosted compositions deliberately share the kernel object rather than restating its policy: naming an image, marking it executable, installing entitlements, writing resource rights and editing protected page-table words all execute tarwin-security's own gated writer in both forms.
        """#)

        DocText("What the tests prove").docHeading(1).tocID("what-tests-prove")

        DocText(#"""
        The alias tests drive production behavior end to end. Image records move from loading to executable and are unloaded through real aliases; entitlement and resource-rights writes land in the protected pages; protected page-table entries cross page boundaries only when their record does; and every operation leaves the calling CPU's window inaccessible again. Cross-CPU tests prove that an alias held by one virtual CPU neither permits a store nor supplies an open window on another. The benchmark compares image-lifetime and read costs beside small and large populated tables, because the alias mechanism addresses one open page directly and must not scan the table population.
        """#)

        DocText(#"""
        This remains hosted development evidence. It proves the production kernel policy against faithful memory-enforcement behavior in the hosted machine; it does not replace permission-overlay, protection-key or supervisor-access prevention evidence on the reference processors.
        """#)
        DocText(#"""
        The supplemental conformance row `hosted.security.protected-memory` runs production protected-data image lifecycle stores through both forms and proves that direct stores are refused by the alias form and faulted by the keyed form.
        """#)
    }
}
