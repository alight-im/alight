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
