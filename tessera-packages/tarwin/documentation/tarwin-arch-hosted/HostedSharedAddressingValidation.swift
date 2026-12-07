import DocKit

/// Conceptual contract of hosted shared-virtual-addressing validation: how
/// tarwin-mm's production binding table joins the hosted IOMMU's PASID,
/// PRI and device-translation-cache behavior, and what remains outside the
/// hosted evidence boundary.
@DocPage(
  title: "Hosted shared virtual addressing validation",
  path: "tarwin/arch-hosted/shared-virtual-addressing")
enum HostedSharedAddressingValidation {
  static let content: [DocNode] = DocContentBuilder.build {
    DocText(#"""
    Shared virtual addressing lets a device address memory through a process's own page tables. The correctness rule is therefore not merely that bytes move. The device must receive exactly the process mapping's permissions, page requests must name the exact binding whose translation context raised them, memory revocation must reach device translation caches beside processor caches, and a request queued across teardown must never become valid again if the same device and PASID are later rebound.
    """#)

    DocText(#"""
    Tarwin splits that responsibility deliberately. tarwin-mm owns the fixed-capacity `SharedVirtualAddressingTable`: duplicate rules, process identity, generation-safe unbind handles, nonzero page-table epochs and permission servicing. The hosted machine owns the hardware facts: PASID admission, PRI queue capacity and response groups, unit and device translation caches, faults, and the actual DMA transfer. `HostedSharedVirtualAddressing` is the composition edge between them.
    """#)

    DocText("Two-sided publication").docHeading(1).tocID("two-sided-publication")

    DocText(#"""
    A binding is not published in one table and then casually mirrored in the other. `bind` first lets tarwin-mm allocate the exact fixed binding record and epoch, then binds the registered hosted page table to the same device and PASID in the hosted IOMMU. If hardware refuses — because the PASID is outside the enabled width, already bound, attached to another kind of domain or incompatible in page size — the production binding is rolled back before nil is returned. A failed hardware publication therefore cannot consume binding capacity or leave an invisible process capability behind.
    """#)

    DocText(#"""
    Unbinding runs in the opposite safety order. The unbind callback invalidates the whole PASID in the IOMMU's cache and in the device's ATC before removing the hosted binding. Only if those hardware steps succeed does tarwin-mm retire its record. This ordering matters because cached translations remain usable after a table edit by design; publishing teardown while such a translation survives would let a device write memory whose backing may already have a new owner.
    """#)

    DocText("Requests and epochs").docHeading(1).tocID("requests-epochs")

    DocText(#"""
    A hosted PRI request carries device, PASID, page, write intent and response group. It does not carry Tarwin's process identity or page-table epoch. The adapter supplies those by consulting the live two-sided binding when it takes the request. The resulting `DevicePageRequest` is the production shape tarwin-mm services: the process is explicit and the epoch belongs to the exact binding, so a stale request cannot be confused with a later binding that happens to reuse the same tuple.
    """#)

    DocText(#"""
    When teardown wins the race, conversion does not manufacture an authenticated request. The adapter answers the hardware request invalid and counts it as stale. That is not a dropped request: the device's response group is still completed, but no translation is published and no backing restoration runs. This behavior is the hosted evidence for the epoch rule of section 13.12.
    """#)

    DocText("Revocation").docHeading(1).tocID("revocation")

    DocText(#"""
    Process memory revocation has a device half. `invalidateProcess` walks tarwin-mm's process-wide binding index, so the cost is the process's own bindings rather than every binding in the system, and invalidates the exact page range in both the unit cache and device ATC for each binding. Tests deliberately prove the hardware ordering: a cached access still completes after the page-table edit, then stops reaching memory after the exact invalidation. The port does not pretend translation caches are coherent when the architecture says they are not.
    """#)

    DocText("Scale and evidence boundary").docHeading(1).tocID("scale-evidence-boundary")

    DocText(#"""
    Binding records and process registrations are fixed at construction. Bind, unbind, request conversion and invalidation do not allocate or scan unrelated slots. The package scale test measures small and large batches of real two-sided bind/unbind operations; conformance exercises real hosted DMA, exact write refusal, authenticated PRI identity, ATC revocation, stale teardown and post-unbind refusal.
    """#)

    DocText(#"""
    This evidence closes the hosted composition edge, not the whole memory-fault system. Full compression, swap and file restoration still belongs to the composition that calls tarwin-mm's complete fault servicing and installs the resulting architecture translation. The hosted row `hosted.memory.shared-virtual-addressing` is development-only HS-017 evidence and is not a substitute for native acceptance on reference architectures.
    """#)
  }
}
