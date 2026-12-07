import DocKit

@DocPage(title: "Measured boot and firmware services", path: "tarwin/boot/measured-boot")
enum MeasuredBootDocumentation {
  static let content: [DocNode] = DocContentBuilder.build {
    DocText(#"""
    Measured boot is machine evidence, not merely a byte format. The kernel
    walks the pinned crypto-agile event log, requires the boot-set and boot-
    configuration measurements in their specified positions and replays the
    log into PCRs 8, 9 and 12. Those replayed values must equal reads of the
    live machine registers; a self-consistent substituted log is not evidence
    of the machine that booted. A firmware boot binds the handed archive
    through PCR 8 and must have no PCR 12 extension. A handoff carrying the
    soft-reboot bit instead ends at the canonical PCR 12 measurement of the
    handed replacement archive, while PCRs 8 and 9 remain the chain evidence
    of the original firmware boot. In either mode PCRs 8 through 12 are
    exact-software registers rather than a general extension space: unknown
    extend events, non-measurement event types, noncanonical snapshot or
    soft-reboot identities and process measurements after their epoch's
    snapshot are refused before the live-register comparison. A firmware
    handoff also refuses PCR 10 and PCR 11 history outright: the kernel has
    not yet had an opportunity to measure a process or snapshot, so only a
    continuous soft-reboot chain can legitimately carry those measurements.
    EV_NOACTION records remain non-extending log records.
    """#)

    DocText("DICE admission").docHeading(1).tocID("dice-admission")
    DocText(#"""
    A secure-element machine has no PCRs for the live-register comparison,
    but it does not receive a weaker measurement contract. DICE admission
    uses the same closed TCG log shape, exact boot-set digest binding,
    canonical process, snapshot and soft-reboot ordering and continuous
    history rules. Its machine binding is exact derivation accounting: the
    element must be readable and unlocked, and its public derivation count
    must account for the initial boot-set derivation, a developer-mode
    derivation when measured and every runtime derivation represented in the
    log. `EarlyBootComposition.admitDiceMeasuredBoot` records the admitted
    public chain and count so later runtime measurement can advance exactly
    that state rather than silently adopting an unrecorded derivation. The
    PCR values in the resulting evidence are logical continuation state for
    the TCG log, not claims about hardware registers the machine does not
    have.
    """#)

    DocText("Pinned evidence ownership").docHeading(1).tocID("ownership")
    DocText(#"""
    Verification does not make the pinned log or boot-set bytes disposable.
    They remain the measurement authority for the rest of boot composition,
    so later parser, inventory, publication, startup-state and capability-
    state writes are validated against them. The composition can only begin
    these overlap proofs when the caller presents the pinning, and every
    refusal remains pre-write.

    Verification also preserves the exact digest carried by the PCR 9 boot-
    configuration event. In a firmware boot that digest cannot be
    authenticated during the first log walk because the archive inventory has
    not yet identified which member is the configuration; pretending otherwise
    would duplicate archive parsing in the measurement layer. Boot-set
    inventory admission completes the proof by hashing exactly the digest-
    validated `boot.json` payload and refusing the inventory when the measured
    event names different bytes. In a soft-reboot handoff the same PCR 9
    digest is evidence about the original firmware chain rather than the
    replacement configuration, so the evidence object says so explicitly;
    inventory validation relies on the final PCR 12 digest of the complete
    replacement archive instead of mistaking the old digest for current
    configuration evidence.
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

    Secure Boot, debug-image and standard-installation bits remain
    authenticated handoff facts with different producers and no independent
    event-log encoding. The soft-reboot bit is different: section 29.3 makes
    PCR 12 the machine measurement of that entry path. Verification therefore
    requires the bit and the log to agree in both directions. A soft-reboot
    handoff must end at the canonical extended `Tarwin soft reboot boot set`
    event carrying SHA-256 of exactly the archive in memory, every PCR 12
    extension must use that identity and follow a system-snapshot measurement
    of the epoch it leaves, and a handoff without the bit refuses any PCR 12
    extension as contradictory machine state. Multiple soft reboots are valid
    chain history; the final PCR 12 event is the current commit edge.
    """#)

    DocText("Log continuation").docHeading(1).tocID("continuation")
    DocText(#"""
    The handoff names only the bytes firmware already used in its event log;
    it does not name append capacity. Treating spare bytes after that extent
    as writable would therefore be an ownership invention. The composition
    instead copies the exact verified prefix into caller-pinned continuation
    memory and issues one noncopyable `BootMeasurementLog`. The copy is made
    only after its whole pinned extent has been proved disjoint from the
    immutable handoff, measured log and boot set and every admitted inventory,
    startup or capability artifact. Its bytes are fingerprinted against the
    bytes live-PCR verification used, so a well-formed substitution after
    verification cannot become another history.

    Admission validates and replays the handed prefix once. The continuation
    keeps PCR 10, PCR 11 and PCR 12 chain state in fixed storage, and each
    runtime measurement hashes only its input, appends one event and performs
    that measurement's TPM transaction. Measurement cost does not grow with
    log history. Once issued, the continuation memory is itself boot evidence:
    later inventory, processor publication, startup-state and capability-state
    writes must be disjoint from it. The object deliberately exposes bytes
    read-only; append authority exists only through measurement methods so
    callers cannot write an event whose digest was never extended into the
    machine's TPM. Early-process measurement goes one step further at the
    composition boundary: `measureBootSetProcess` chooses a process member
    from the digest-validated boot-set inventory and supplies both its exact
    payload extent and canonical archive path bytes, so a PCR 10 event cannot
    be bound to caller-substituted image bytes or a caller-invented label.
    System-root measurement is bound the same way: composition takes the
    expected PCR 11 root from the boot-set inventory rather than from a caller
    parameter, publishes it under the canonical system-snapshot event label
    and pre-flights mismatch and capacity before any machine transaction.
    Soft-reboot measurement has a different authority boundary because the
    replacement archive is not part of the booted train's inventory. The
    update composition must first load, pin and authenticate those bytes as
    tarboot would; `EarlyBootComposition.measureSoftRebootBootSet` then binds
    the measurement commit edge to exactly those pinned bytes, publishes the
    canonical `Tarwin soft reboot boot set` event and permits only one such
    measurement in a boot composition. Archive shape, overlap and continuation
    capacity are pre-flighted so correctable update-path geometry cannot stop
    the machine's log, while an uncertain TPM transaction remains terminal.
    """#)

    DocText("CRB transport authority").docHeading(1).tocID("crb-transport")
    DocText(#"""
    ACPI's TPM2 table is interface evidence, not permission to write a TPM.
    `EarlyBootComposition.admitTPMCRBControlSurface` consumes that evidence a
    second time and only for the direct command-response-buffer start method.
    It requires the contiguous population in which locality zero's window
    immediately precedes the ACPI-published control area, rejects every ACPI,
    SMC, FF-A or Pluton doorbell as a different machine mechanism and requires
    the complete register aperture to be a hole in the immutable memory map.
    Device bytes may not overlap even reserved memory backing because device
    writes and memory ownership cannot share physical bytes.

    The result is a noncopyable physical-address token, not a mapping. Kernel
    architecture code maps exactly that aperture with device-memory attributes
    and consumes the token in `TPMCRBMemoryMappedRegisters`; the transport
    still validates the device-published command and response window addresses
    before every command. Ordering is explicit architecture evidence through
    `TPMCRBMemoryOrdering`: volatile access is not a DMA/device barrier. ACPI
    `_CRS` interpretation, disjoint CRB windows, TIS/FIFO resource discovery
    and secure-world doorbells remain separate composition surfaces rather
    than guesses folded into this token.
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
    digest-validated inventory of that measured boot set, the measured kernel
    image extent and a randomized allocator range disjoint from the kernel's
    virtual image. Ordering and layout validation are deliberately preflighted
    before the one-shot heap transition is consumed.
    """#)
  }
}
