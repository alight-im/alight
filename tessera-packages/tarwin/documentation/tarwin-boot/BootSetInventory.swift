import DocKit

@DocPage(title: "Kernel boot-set inventory", path: "tarwin/boot/boot-set-inventory")
enum BootSetInventoryDocumentation {
  static let content: [DocNode] = DocContentBuilder.build {
    DocText(#"""
    The kernel boot set is a TIRA archive, but archive well-formedness alone is
    not boot authority. Kernel composition inventories the exact immutable
    bytes measured into the boot log, proves that those bytes have not changed
    since live-PCR verification, resolves every role the kernel must start or
    preserve and authenticates each selected member against its directory
    digest before the inventory exists.
    """#)

    DocText("Measured bytes, not caller substitution").docHeading(1).tocID("measured-bytes")
    DocText(#"""
    `EarlyBootComposition.admitKernelBootSetInventory` takes only trusted
    installation-policy driver names and digest scratch. It does not take an
    archive pointer. The archive is the pinning already presented to measured-
    boot verification, and admission recomputes a SHA-256 fingerprint of those
    bytes before parsing them. A well-formed replacement written after
    verification is therefore substitution evidence, never a second opinion
    about what booted.

    The inventory is exact-once. Failure validates inertly and consumes no
    boot authority, because correction can still supply valid policy evidence;
    success is immutable because the same machine cannot later have a second
    complete inventory of one immutable boot set. Member extents refer into the
    measured pinning rather than copying payloads into composition-owned memory.

    Inventory admission also completes the firmware-boot PCR 9 measurement
    proof. Live-PCR equality proves that the machine extended the digest
    written in the event log, but by itself it does not prove that digest
    describes the boot configuration in the archive. Once the complete
    inventory has identified `boot.json`, admission hashes exactly that
    payload with SHA-256 and compares it with the digest captured from the
    verified configuration event. A mismatch is measurement substitution
    evidence and the inventory artifact never exists. In a soft-reboot
    handoff PCR 9 belongs to the original firmware chain, so this comparison
    is deliberately skipped: the replacement `boot.json` is authenticated as
    a member of the complete archive whose final PCR 12 measurement was
    verified against the handed bytes, not by the old chain's configuration
    measurement.
    """#)

    DocText("Roles and installation policy").docHeading(1).tocID("roles")
    DocText(#"""
    Fixed roles are required namespace facts: the kernel image, boot
    configuration, `tessera.init`, DeviceKit manager, `LibTessera` and the
    system-image root hash. Boot-device drivers are different: their paths are
    installation policy supplied in load order, so inventory validates the
    policy itself before consulting the archive. There may be no more than
    sixteen drivers or sixteen device-tree overlays, policy paths must be
    distinct, inside `drivers/`, free of traversal or separator abuse, and
    disjoint from the fixed roles and overlay namespace.

    Compression is refused for selected members because the early kernel has
    no codec authority and must measure exactly the bytes it will interpret.
    The system-image root is exactly thirty-two bytes and must be nonzero; it
    becomes the fixed storage compared with the root measurement before the
    image is mounted. Digest verification runs in deterministic fixed-role,
    policy-driver and overlay order, making the first failure exact evidence
    rather than an accident of archive iteration order.
    """#)

    DocText("Boundary with later consumers").docHeading(1).tocID("boundary")
    DocText(#"""
    The inventory fixes location, size, compression status and digest-validated
    member bytes. It deliberately does not parse executable format, interpret
    boot configuration, authenticate signature notes, decode entitlements or
    validate loader records. Those are separate consumers' proofs over the same
    immutable extents. Keeping them out of inventory prevents a parser's policy
    choice from replacing the machine evidence that says which bytes were
    measured.
    """#)

    DocText("Configuration consistency").docHeading(1).tocID("configuration-consistency")
    DocText(#"""
    `EarlyBootComposition.admitBootConfiguration` is the kernel's consistency
    reading of the inventory's digest-validated `boot.json`, not a second
    configuration source. It re-proves the immutable archive fingerprint,
    parses the closed canonical wire form without allocation and compares the
    configuration's slot and requested kernel-option bitmask with the immutable
    TBIB fields. Equality is required because the entering firmware or kernel
    derives both facts from the same authenticated bytes; a difference is
    handoff corruption or substitution evidence even when every individual
    structure is well formed. This applies equally to a soft-reboot handoff:
    the replacement kernel must carry forward exactly the machine facts and
    describe the replacement slot in its equivalent boot-information block.

    The composition stores only the resulting slot, option mask and security
    version. Flag spellings are validated for canonical form and ordering but
    not interpreted: signature policy already decided which flags the measured
    kernel image allows, and individual command-option meanings remain train-
    specific consumers' policy. Admission is exact-once so a later parse cannot
    become a replacement opinion about immutable measured bytes.
    """#)

    DocText("Inventory-bound process measurement").docHeading(1).tocID("process-measurement")
    DocText(#"""
    PCR 10 launch measurement consumes the inventory directly.
    `EarlyBootComposition.measureBootSetProcess` slices `tessera.init`, the
    DeviceKit manager or a policy boot driver out of the immutable measured
    archive extent; it has no parameter through which a caller can substitute
    other image bytes. The event label is also the member's canonical path
    bytes inside the archive, rather than a second identity string supplied
    beside the payload. For a boot driver the process selector chooses the
    installation-policy load-order position, while the log event names the
    exact digest-validated member path.

    Inventory admission retains SHA-256 measurement-continuity evidence for
    every early-process payload and canonical path. Payload SHA-256 is
    observed in the same ordered pass that proves the member's BLAKE3
    directory digest, so it cannot describe bytes substituted between
    validation passes. Immediately before a PCR 10
    transaction the composition hashes exactly the bytes it will measure
    and exactly the path bytes it will publish, comparing both with those
    fixed admission digests. Once the path digest matches, the transaction
    publishes a fixed-storage copy of those path bytes rather than rereading
    mutable archive memory. Payload or path mutation after inventory
    admission is exact pre-machine substitution evidence and neither consumes
    the process measurement nor stops the log. On a TPM machine the same
    payload digest is also the digest the TPM must return from streaming the
    bytes, closing the remaining mutation window rather than hashing a second
    possibly different image.

    Measurement requires heap establishment because no early process can be
    admitted or entered before dynamic kernel composition exists. Continuation
    capacity, overlap, image, label and TPM-window shape is pre-flighted so a
    caller's correctable mistake cannot stop the measurement log. Only a
    machine transaction or live-register failure after validation is terminal
    measurement uncertainty. The first initial measurement of each process is
    exact-once in the composition; it is evidence for launch measurement, not
    executable-format validation, dependency resolution, entitlement authority,
    process creation or entry.

    PCR 11 uses the same inventory boundary. `measureBootSetSystemSnapshotRoot`
    takes the observed root evidence from the snapshot consumer but never takes
    the expected root as a caller parameter: the expectation is the inventory's
    digest-validated `system.trfs.root` payload. The event label is the
    canonical `Tarwin system snapshot` spelling. Root mismatch and geometry
    are pre-flighted before any TPM command, while a post-validation machine
    failure remains terminal uncertainty. The operation is measurement evidence
    only; TRFS root authentication, snapshot pinning and mount authority stay
    with the storage composition.
    """#)
  }
}
