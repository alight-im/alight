import DocKit

@DocPage(title: "Firmware services admission", path: "tarwin/boot/firmware-services")
enum FirmwareServicesDocumentation {
  static let content: [DocNode] = DocContentBuilder.build {
    DocText(#"""
    The kernel trusts nothing firmware left behind until the exact bytes
    carrying it have been validated inside memory the caller pinned for the
    purpose. This page covers the three firmware-facing surfaces of the boot
    package: the TPM command transports, the UEFI runtime services table and
    the firmware CPU and console inventories published through ACPI tables
    and flattened device trees.
    """#)

    DocText("TPM command transports").docHeading(1).tocID("tpm")
    DocText(#"""
    The CRB transport is locality zero only. After locality assignment and
    command-ready it validates the device-published command and response
    windows against the caller-bound physical memory: overlapping windows
    are permitted only as one identical extent, because anything else would
    let the device alias the machine's command bytes with its reply. Copies
    cross ordered memory boundaries, exactly one start is issued per
    command, and bounded polling, malformed replies, device errors and even
    locality-release failure are terminal transport failure with exact
    public evidence, a boot that cannot prove what the TPM answered has no
    measured meaning. The FIFO transport carries the same command contract
    over the byte-oriented legacy interface, including the monotonic counter
    and entropy commands both transports share.

    `admitACPITPM2Interface` is the firmware-discovery edge in front of those
    transports. It walks the checksum-valid RSDP and XSDT once, admits at
    most one revision-4 TPM2 table, validates its platform class, reserved
    bytes, start method, control-area shape and event-log tail, and rebinds
    every consumed table extent against the immutable handoff memory map. The
    table or its control area may not overlap allocator-owned memory, while a
    control area outside RAM coverage remains device evidence for the later
    transport proof rather than something discovery pretends to have mapped. A
    nonzero log-area address must be exactly TBIB's event-log address and its
    minimum length must cover the handed used extent, so ACPI cannot become a
    second opinion about where measurement evidence lives. The artifact is
    evidence only: CRB or TIS register windows, `_CRS` data and mailbox
    doorbells remain separate transport proofs, while valid absence of a TPM2
    table is itself an exact-once negative machine answer.

    The monotonic counter surface (`TPMCounter`) implements the anti-rollback
    floor transport: counter creation is platform-hierarchy work with a
    bounded increment budget, increments are exact and the read-validated
    counter value is the only evidence a floor move ever consumed. TPM
    entropy is a bounded adjunct source, never the machine's only seed: the
    immutable boot information block's entropy words remain the boot seed
    whose admission and exact-once consumption the composition enforces.
    """#)

    DocText("UEFI runtime services").docHeading(1).tocID("uefi")
    DocText(#"""
    `admitUEFIRuntimeServices` performs one total validation of the system
    table and the runtime services table inside the caller's pinned physical
    window before any service is invoked. Both table envelopes must carry
    valid signatures, checksums computed with the checksum field zeroed,
    zero reserved words and header sizes covering every entry point of the
    interface; the runtime services pointer must be aligned and inside the
    window, because validation that reads memory the caller never pinned is
    no validation. Timekeeping, the monotonic count, the variable services
    and reset are required entry points, a checksum-valid table publishing
    none is exact terminal evidence, while capsule services are optional.

    `setVirtualAddressMap` and `convertPointer` are never called: services
    are invoked at their physical entry points, so firmware requiring
    virtual-mode runtime services is outside the supported boot population.
    The boot services pointer is never read because boot services end at the
    handoff; a kernel that kept calling them would be consuming memory and
    authority the firmware composition already tore down. Invocation copies
    arguments and results across the boundary exactly once per call and
    treats any service-level failure as the caller's terminal evidence, not
    as a retryable inconvenience.
    """#)

    DocText("ACPI and device-tree inventories").docHeading(1).tocID("inventory")
    DocText(#"""
    Kernel ACPI processor discovery revalidates the RSDP, XSDT and exactly
    one MADT inside the caller's physical-address-indexed pinned window
    before using firmware's CPU inventory. Both RSDP checksum forms, the
    XSDT checksum and the MADT checksum cover exactly their declared bytes,
    and a child-table entry outside the pinned window is a discovery refusal
    because it cannot be proven not to name a second MADT. The MADT parser's
    checked form distinguishes table truncation, checksum failure, malformed
    processor records, wrong-family records, duplicate hardware or ACPI
    identities, empty inventory and scratch capacity, so malformed firmware
    never collapses into an undifferentiated bad boot. Flattened-device-tree
    discovery carries the same exactness for the SoC population: the tree's
    own structure is validated inside its pinned extent before one CPU node
    is believed, and both parsers preserve immutable firmware order because
    later publication order is evidence, not convenience.

    Duplicate detection is indexed rather than pairwise at the 4,096-processor
    ceiling. Discovery cannot use heap storage, so each parser carries
    boot-only open-addressed index slots beside the output elements, never
    passes half full and confirms every hash hit against the exact staged
    identity. The validation remains exact rather than probabilistic:
    collisions only extend a probe chain, and a repeated identity keeps its
    namespace-specific inventory-index refusal while the machine's boot cost
    stays linear on the largest population Tarwin admits.

    Serial console discovery follows the same discipline for the debug
    console surface: the ACPI SPCR table and the device-tree chosen console
    each admit a 16550-compatible UART only after their own bytes validate,
    so the kernel's earliest output never depends on unvalidated firmware
    claims.
    """#)

    DocText("x64 wakeup mailbox admission").docHeading(1).tocID("mailbox")
    DocText(#"""
    The x64 multiprocessor-wakeup mechanism accepts only the exact type-0x10
    length-24 MADT record with mailbox version 1, zero reserved bytes and
    one nonzero page-aligned mailbox wholly inside the pinned window. Absent
    type-0x10 evidence means only that the transport is absent, while
    malformed evidence refuses the mechanism exactly rather than letting a
    later record be guessed at. The reset vector is carried as evidence for
    returning a processor to mailbox polling but is not used for Tarwin's
    one-shot boot startup.
    """#)
  }
}
