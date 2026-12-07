import DocKit

@DocPage(title: "Runtime measurement continuation", path: "tarwin/boot/runtime-measurement")
enum RuntimeMeasurementDocumentation {
  static let content: [DocNode] = DocContentBuilder.build {
    DocText(#"""
    Firmware measurement ends at the handoff, but the machine's measurement
    story does not. The kernel continues the verified TCG event log in
    composition-owned writable memory, measuring early processes, the
    initial system snapshot and any soft-reboot boot set into PCRs 10, 11
    and 12. Every transition is bound to digest-validated machine evidence
    rather than to bytes or labels a caller presents beside it.
    """#)

    DocText("Why the log is copied rather than appended in place").docHeading(1).tocID("continuation")
    DocText(#"""
    The revision-one boot information block names only the used extent of
    the firmware event log and carries no append capacity, so mutation of
    immutable firmware handoff bytes can never be legitimate append
    authority. `EarlyBootComposition.admitMeasuredBootLogContinuation`
    therefore records SHA-256 over the exact bytes verified against the live
    PCRs, refuses every overlap with immutable handoff and admitted
    composition evidence before the first copy byte, copies the prefix into
    caller-pinned memory with room for at least one more event, proves the
    copied fingerprint and replays the complete prefix once. The returned
    noncopyable `BootMeasurementLog` is the machine's one append owner.

    The continuation carries the PCR 10, 11 and 12 chain state in fixed
    storage, so each later measurement performs only the work of that
    measurement: hashing the measured object, staging one event and issuing
    its TPM commands. Admission-time replay remains linear in the one handed
    prefix, but runtime measurement never reparses or re-extends history as
    history grows. The continuation is thereafter write evidence: memory
    inventory, processor publication, startup state and capability state
    transitions all refuse scratch overlapping its exact pinned extent.
    """#)

    DocText("Measurements bound to the digest-validated inventory").docHeading(1).tocID("binding")
    DocText(#"""
    Boot-set process measurement slices `tessera.init`, the DeviceKit
    manager or one installation-policy boot driver directly out of the
    immutable measured boot-set pinning validated by
    `admitKernelBootSetInventory`; there is no parallel caller-selected
    image or identity string. The TCG event label is the member's canonical
    archive path bytes, so a driver event names exactly the measured policy
    member while preserving the inventory's load-order evidence. Admission
    retains SHA-256 over each process payload and path, with payload SHA-256
    observed in the same ordered pass as BLAKE3 member validation, and
    measurement compares those exact bytes again before the machine transaction: mutation
    of either after inventory admission is pre-machine substitution evidence
    rather than a measurement of replacement bytes under the original boot
    set's authority. The TPM form passes the compared digest into the
    continuation itself, so the digest the machine must prove is the same
    digest continuity validation used rather than a second read of the image.
    The event label is a fixed-storage copy made during the same continuity
    check, so path mutation cannot race the later event append.
    In a
    firmware boot the PCR 9 boot-configuration measurement is proven against
    the inventory's exact `boot.json` payload rather than live-register
    equality alone, because PCR equality proves only that firmware extended
    the digest written in the log, not that the digest describes the handed
    configuration. In a soft-reboot handoff that PCR 9 digest belongs to the
    original chain; the replacement configuration is instead inside the
    archive authenticated by the final PCR 12 measurement. The
    initial system-image root measurement uses the inventory's nonzero
    `system.trfs.root` payload as its only expected root. Measurement of the
    initial processes and the snapshot root requires heap establishment: an
    early process cannot be admitted or entered before dynamic kernel
    composition exists.
    """#)

    DocText("Pre-flight geometry").docHeading(1).tocID("preflight")
    DocText(#"""
    Every correctable shape, image validity, overlap with the writable
    continuation, digest-bank geometry, TPM transaction-window size and
    event capacity, is validated before any TPM command or log byte is
    attempted. Caller-shape failure therefore consumes neither the
    measurement nor the machine's one log; only a TPM transaction or
    live-register failure after validation remains terminal measurement
    uncertainty, and an uncertain derivation stops the log rather than
    continuing it on unproven state. Each measurement is exact-once in the
    composition, and each remains measurement evidence only: executable
    format, signatures, dependencies, entitlements, process creation, TRFS
    root authentication and mount authority are separate consumer proofs.
    """#)

    DocText("Soft reboot").docHeading(1).tocID("soft-reboot")
    DocText(#"""
    PCR 12 must describe the software that actually runs next, so
    `measureSoftRebootBootSet` permits exactly one successful measurement in
    the composition and binds it to precisely the pinned archive bytes the
    update composition presents after its own loading, authentication and
    rollback proofs. The event label is the canonical one measurement
    verification shares, so a caller cannot invent a parallel PCR 12
    identity or measure several replacement candidates as though each had
    become the running kernel. The update composition keeps its authority:
    this transition duplicates no signature, target or loader proof.

    The entered kernel's first measured-boot admission is the mirror image
    of that commit edge. When the immutable handoff carries the soft-reboot
    security bit, the verified log must end at this canonical PCR 12 event
    and the event digest must be SHA-256 of exactly the replacement archive
    in memory. Earlier PCR 12 events are valid history when each follows a
    system-snapshot measurement of the epoch it leaves, but only the final
    one authenticates this kernel's boot set. PCRs 8 and 9 are still replayed
    and compared with the live machine because they anchor the continuous
    firmware chain; their boot-set and configuration digests are not
    misread as evidence about the replacement archive. A handoff without the
    soft-reboot bit refuses any PCR 12 extension, since a firmware boot must
    leave that register at its zero cold-boot value.
    """#)

    DocText("DICE composition").docHeading(1).tocID("dice")
    DocText(#"""
    On a DICE machine the kernel-runtime measurements commit as one
    domain-separated secure-element derivation before the matching TCG
    event is appended. Admission is different from a TPM machine because
    there are no live PCRs to compare: `admitDiceMeasuredBoot` validates the
    same closed TCG log shape and boot-set digest binding, then binds the
    secure element's public state by exact accounting. The element must be
    unlocked and its derivation count must equal one initial boot-set
    derivation, one more when developer mode was measured, and one for every
    extended runtime measurement in the continuous history. The public chain
    cannot be recomputed across the pre-handoff firmware prefix, but this
    exact count prevents measurement state and software evidence from
    diverging silently.

    The admitted chain and count are composition-owned continuity evidence.
    Every later DICE measurement rereads the element only after correctable
    geometry has been validated, requires exact equality with the tracked
    state, computes the one post-measurement chain and count, and records
    that advance only after the continuation proves the derivation and event
    append. A locked element or exhausted count is pre-derivation machine
    refusal, while an unrecorded derivation is chain-divergence evidence
    rather than a measurement the log can adopt. TPM and DICE measurement
    forms are not interchangeable within one composition.

    `BootMeasurementLog` and `EarlyBootComposition` carry
    secure-element forms of the same process, snapshot-root and soft-reboot
    operations rather than delegating that ordering to a later attestation
    consumer. The canonical derivation input is the fixed domain
    `Tarwin DICE kernel measurement 1`, the one-byte runtime PCR number and
    the exact event digest; the public chain rule is
    `SHA-256(previous chain || SHA-256(input))`, exposed as
    `tarwinDiceExtendedMeasurementChain` for verifiers and tests.

    Correctable caller geometry is still pre-flighted before the mailbox is
    touched. A locked element or exhausted derivation count is machine-state
    refusal before any derivation and does not append or stop the log. An
    uncertain derivation stops the log without an event, while successful
    derivation followed by an append failure, missing state readback, wrong
    derivation count or wrong public chain is terminal because measurement
    and software evidence may already diverge. Success requires exactly one
    derivation and exact chain advancement, appends the same TCG event as a
    TPM machine and advances the continuation's tracked PCR 10, 11 or 12
    chain. The event log bytes themselves remain immutable handoff evidence
    beyond verification: attestation and DICE consumers read exactly those
    bytes, which is why every later write transition of the composition
    refuses scratch that overlaps them.
    """#)
  }
}
