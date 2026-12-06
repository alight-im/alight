import DocKit

@DocPage(title: "Measured boot and firmware services", path: "tarwin/boot/measured-boot")
enum MeasuredBootDocumentation {
  static let content: [DocNode] = DocContentBuilder.build {
    DocText(#"""
    Measured boot is machine evidence, not merely a byte format. The kernel
    walks the pinned crypto-agile event log, requires the boot-set and boot-
    configuration measurements in their specified positions and replays the
    log into the relevant PCR values. Those replayed values must equal reads
    of the live machine registers; a self-consistent substituted log is not
    evidence of the machine that booted.
    """#)

    DocText("Pinned evidence ownership").docHeading(1).tocID("ownership")
    DocText(#"""
    Verification does not make the pinned log or boot-set bytes disposable.
    They remain the measurement authority for the rest of boot composition,
    so later parser, inventory, publication, startup-state and capability-
    state writes are validated against them. The composition can only begin
    these overlap proofs when the caller presents the pinning, and every
    refusal remains pre-write.
    """#)

    DocText("Security-state consistency").docHeading(1).tocID("security-state")
    DocText(#"""
    The handoff security byte and the measured log are two encodings of facts
    tarboot derived from the same protected boot state. Developer mode is
    explicit in both places because section 25.5 requires it to be measured
    and the kernel also consumes the handoff bit as policy evidence.
    `EarlyBootComposition.admitMeasuredBoot` therefore compares the verified
    log's developer-mode answer with the immutable handoff bit before the
    measured-boot artifact exists. A mismatch is corruption or substitution
    evidence, never a valid machine variation; it writes nothing, records no
    artifact and leaves later boot phases unavailable.

    The comparison is deliberately limited to developer mode. Secure Boot,
    debug-image, standard-installation and soft-reboot bits are authenticated
    handoff facts with different producers and no independent event-log
    encoding, so this layer cannot manufacture a second measurement of them.
    """#)

    DocText("Runtime services").docHeading(1).tocID("runtime-services")
    DocText(#"""
    UEFI runtime services are serialized machine transactions. Admission
    binds the service table to the immutable handoff and memory map and vends
    exactly one caller object. Entry-point and shape validation occur before
    the serialization bit is taken, so malformed calls neither reach firmware
    nor leak the one machine access path. Runtime-service ownership is boot
    evidence rather than a general-purpose allocation or driver interface.
    """#)

    DocText("Heap authority").docHeading(1).tocID("heap")
    DocText(#"""
    Heap establishment is terminal composition evidence. It requires the
    exact-once boot-entropy seed transfer, verified measured boot, the
    measured kernel image extent and a randomized allocator range disjoint
    from the kernel's virtual image. Ordering and layout validation are
    deliberately preflighted before the one-shot heap transition is consumed.
    """#)
  }
}
