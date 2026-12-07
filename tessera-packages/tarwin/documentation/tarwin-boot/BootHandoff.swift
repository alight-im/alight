import DocKit

@DocPage(title: "Kernel boot handoff", path: "tarwin/boot/handoff")
enum BootHandoffDocumentation {
  static let content: [DocNode] = DocContentBuilder.build {
    DocText(#"""
    The kernel consumes exactly one revision-one Tarwin boot information block,
    a fixed 4 KiB little-endian handoff. The producer writes every field and
    memory-map descriptor before publishing the final magic byte; the kernel
    admits it only after validating the train window, reserved bytes, extents,
    ordering and ownership of every artifact named by the block.

    Admission is ownership evidence rather than parsing convenience. The boot
    information block, serialized memory map, boot set, kernel reservation,
    framebuffer, event log, firmware tables and panic record must all be
    disjoint. Deep handoff validation therefore proves that later boot
    composition can distinguish immutable producer evidence from mutable
    kernel scratch without trusting labels in the handoff itself.
    """#)

    DocText("Byte and region protocol").docHeading(1).tocID("protocol")
    DocText(#"""
    Memory-map records are 32-byte revision-one descriptors. Their physical
    extents are sorted, non-overlapping and exactly representable in the
    handoff's little-endian encoding. Streaming decoders expose byte-at-a-time
    admission so fixed-memory boot code never allocates merely to consume the
    handoff.
    """#)

    DocText("Previous panic record").docHeading(1).tocID("panic-record")
    DocText(#"""
    Offset 208 carries only the base of the previous kernel's panic-record
    region. Its capacity is not a second boot-block field: the one memory-map
    descriptor of the panic-record kind whose base equals that address owns
    the complete extent. `EarlyBootComposition.admitPanicRecord` joins those
    immutable facts into `PanicRecordExtent`, including the descriptor's
    firmware attributes, so diagnostic and recovery consumers never treat an
    interior address as the base or read beyond memory the handoff owns.

    A zero block address is positive negative evidence that the boot carries
    no previous record. A positive admission rewalks the complete pinned map,
    including descriptors after the match, because trailing mutation is still
    mutation of immutable handoff evidence. Validation writes nothing and
    consumes nothing; either the positive extent or the negative answer is
    exact-once once admitted. The artifact is ownership evidence only: the
    consumer must still validate the committed panic-record format before
    believing any byte of the record.
    """#)

    DocText("Immutable-map substitution refusal").docHeading(1).tocID("map-substitution")
    DocText(#"""
    Handoff admission validates the memory-map descriptor stream once, but
    that stream remains caller-pinned while later phases use it to bind boot
    artifacts. Structural revalidation alone would accept a well-formed
    substituted map as a second opinion about the machine. The composition
    therefore records a SHA-256 fingerprint of exactly the admitted descriptor
    bytes and refuses a later ownership walk when the pinned bytes no longer
    match, even if their replacement remains structurally valid. Spare pinning
    capacity after the final descriptor is not boot evidence. The digest costs
    one linear pass over bytes already being validated, allocates nothing and
    never copies or takes ownership of the variable-sized map.
    """#)

    DocText("Firmware and soft-reboot producers").docHeading(1).tocID("producers")
    DocText(#"""
    The boot-information format is intentionally the same whether tarboot or
    the leaving kernel produced it. The soft-reboot security bit is therefore
    not a license to relax validation: memory ownership, train shape, boot-set
    placement, event-log pairing and kernel-entry facts are admitted by the
    same handoff rules. The bit changes only the interpretation of machine
    facts whose producer differs. PCRs 8 and 9 remain measurements of the
    original firmware chain; the replacement boot set is authenticated by the
    final PCR 12 measurement, and slot, kernel-option and security-state
    fields are the new handoff's own consistency evidence. Treating the block
    as equivalent in shape but explicit in measurement provenance is what
    lets one composition implementation serve both entry paths without
    mistaking old chain evidence for the replacement archive.
    """#)

    DocText("Composition boundary").docHeading(1).tocID("composition")
    DocText(#"""
    `EarlyBootComposition` is the kernel's one machine-reaching early-boot
    sequence. Handoff admission must precede memory-inventory establishment;
    inventory establishment must precede processor startup, machine-security
    activation and heap establishment. Every refusal is exact and pre-machine,
    and failed validation writes nothing outside caller-owned scratch whose
    ownership was already proven.
    """#)
  }
}
