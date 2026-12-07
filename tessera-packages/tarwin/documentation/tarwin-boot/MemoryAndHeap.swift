import DocKit

@DocPage(title: "Memory inventory and heap establishment", path: "tarwin/boot/memory-and-heap")
enum MemoryAndHeapDocumentation {
  static let content: [DocNode] = DocContentBuilder.build {
    DocText(#"""
    The kernel's dynamic life begins with two exact transitions: the
    immutable firmware memory map becomes the machine's usable-memory
    inventory, and the inventory becomes the one-shot establishment of the
    boot heap inside its randomized allocator range. Both are ownership
    proofs, not convenience parsers: every scratch extent is proven disjoint
    from immutable boot evidence before the first byte is written, and the
    ordering of the phases is itself machine evidence.
    """#)

    DocText("Memory inventory establishment").docHeading(1).tocID("inventory")
    DocText(#"""
    `EarlyBootComposition.establishMemoryInventory` re-walks the pinned
    memory-map descriptor stream whose ownership handoff admission proved.
    The stream is immutable machine evidence, so before any use the
    composition reproves the cryptographic fingerprint recorded at
    admission: a well-formed substituted map is refused as mutation evidence
    rather than accepted as a second opinion about the machine, and wrong
    physical addresses remain caller substitution before the fingerprint is
    even compared. Revalidation is structural as well, the fingerprint
    covers exactly the admitted descriptor bytes, never spare pinning
    capacity, so a stream malformed at rewalk means the bytes changed after
    admission.

    The usable-memory inventory is written into caller scratch whose worst
    case is exactly derivable before the first output write: one usable
    extent per memory-map descriptor. The scratch must be representable,
    aligned for the region records it carries and disjoint from the boot
    block, the map itself, the processor inventory, the pinned event log,
    the measured boot set and the measurement continuation. A write
    transition that cannot prove that disjointness is refused pre-write and
    consumes nothing. Zero usable memory and arithmetic overflow in any
    descriptor are exact refusals, because the machine they would describe
    cannot run a kernel at all.
    """#)

    DocText("Heap layout as a proof object").docHeading(1).tocID("layout")
    DocText(#"""
    `KernelHeapLayout` plans one upper-half allocator-range layout whose
    first pages are guard, heap object, guard, large-range port view, guard
    and then the heap extent. The extent is one sixteenth of usable memory
    clamped to 4 MiB through 512 MiB and rounded up to a whole page because
    it is established through page mappings. The plan is a proof object: no
    page is mapped and no frame is consumed while it is computed, but every
    extent it names is page-aligned, inside the separately randomized
    allocator range and ordered before any device mapping. The range base
    is the kernel virtual-memory composition's own randomized draw; the
    layout validates that it is an upper-half page boundary and never
    chooses a replacement, because substituting an address would destroy the
    draw's provenance. Device mappings descend from the range end through
    `BootDeviceMappingPlanner` with one unmapped page beneath each mapping
    and never cross the heap extent's end.
    """#)

    DocText("One-shot establishment ordering").docHeading(1).tocID("ordering")
    DocText(#"""
    Establishment itself is one-shot ordering evidence: handoff admission,
    memory inventory, complete processor publication and machine-security
    activation must each happen exactly once and in that order before the
    heap may be established, and the heap transition itself is exact-once.
    The ordering refusals are not renumbered per phase, they are the
    composition's own evidence vocabulary, so a caller that reaches for the
    heap early learns exactly which machine fact is missing rather than a
    generic not-ready. Heap establishment additionally requires the admitted
    boot entropy evidence, the architectural entry-state artifact bound to
    the admitted handoff address, the digest-validated boot-set inventory
    with its archive fingerprint re-proven, and the protected measurement
    continuation where one exists: dynamic kernel composition may not begin
    before the measured early-process, driver and system-root extents exist,
    nor after those bytes were replaced.
    """#)

    DocText("Why ordering is evidence").docHeading(1).tocID("why-ordering")
    DocText(#"""
    Every early-boot phase is pre-machine or machine-reaching in an exact
    order because later proofs cite earlier ones. Processor publication
    orders itself in immutable firmware inventory order; startup-state
    scratch is proven disjoint before the hold artifact lets a byte be
    written; capability reduction composes over published processors rather
    than firmware claims. If any of these ran after the heap existed, their
    scratch could silently be heap memory and their refusal evidence would
    be meaningless; if the heap ran before them, the machine would have
    dynamic composition built on inventory it never validated. The exact-once
    ordering is therefore not ceremony but the machine's proof that every
    later allocation descends from authenticated boot evidence.
    """#)
  }
}
