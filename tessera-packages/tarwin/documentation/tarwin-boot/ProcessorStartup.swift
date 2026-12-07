import DocKit

@DocPage(title: "Processor startup and machine security", path: "tarwin/boot/processor-startup")
enum ProcessorStartupDocumentation {
  static let content: [DocNode] = DocContentBuilder.build {
    DocText(#"""
    Secondary startup is all-or-nothing and is driven at most once by the
    boot composition. The controller walks the immutable firmware inventory
    in order, uses the transport admitted for the machine and records whether
    each secondary entered kernel memory. Publication refuses incomplete or
    substituted evidence instead of exposing a partial machine as complete.
    """#)

    DocText("Mutable state ownership").docHeading(1).tocID("state-ownership")
    DocText(#"""
    Startup-state and capability-reduction state are caller-pinned mutable
    memory. Direct constructors necessarily initialize that memory, so the
    composition provides mediated admission for the artifacts it will later
    drive. Mediated admission first proves the whole mutable extent disjoint
    from the immutable handoff, memory map, memory inventory, processor
    inventory artifacts and measured-boot evidence. Only then may admission
    zero the state. This is the write-nothing ownership rule applied before
    initialization, not merely a post-hoc overlap diagnosis. The overlap proof
    also outranks inventory, processor-hold and identity comparisons: once the
    proposed state memory is corruption evidence, those comparisons cannot be
    allowed to describe the machine as though initialization had not been the
    cause. Admission is
    exact-once for a distinct backing artifact; re-admitting the same backing
    mutable-state memory and shape before its machine transition is idempotent
    because it is the same artifact. Startup drives, processor publication and machine-
    security activation require these mediated artifacts. A directly
    constructed controller or reduction can be useful evidence about its own
    buffers, but it is never composition authority for reaching the machine.

    Processor publication is the completion edge of that ownership lattice.
    The exact entries the controller writes become immutable machine evidence
    even though their backing storage remains caller-pinned; spare capacity
    after the written population is not part of the artifact. Composition
    records the written extent at the successful all-or-nothing transition
    and thereafter refuses inventory parsing, capability-state admission and
    measured-log continuation copies whose scratch would overwrite it. The
    reverse direction is protected too: publication refuses output that
    overlaps already-admitted startup or capability state before writing any
    entry, and capability admission refuses state overlapping a population
    already published. These are pre-write evidence failures, so the bytes they
    protect remain available for diagnosing which artifact the caller tried
    to destroy.
    """#)

    DocText("Capability reduction").docHeading(1).tocID("capabilities")
    DocText(#"""
    Machine capability evidence is reduced as an associative and commutative
    intersection across every published processor. Reduction state is one-shot
    per inventory index; incomplete or overwritten entries are exact evidence
    failures. Machine-security activation compares the reduced evidence with
    the published processor population and consumes the one machine-security
    transition only after all composition evidence agrees.
    """#)

    DocText("Primary processor entry state").docHeading(1).tocID("primary-entry")
    DocText(#"""
    Section 6.6 is a contract for the boot processor as well as for every
    secondary. Architecture entry code samples its control and argument
    registers atomically at the kernel entry instruction; later kernel code
    may change paging, interrupt and feature state, so a later sample cannot
    reconstruct that instant. Boot composition validates the sample with the
    architecture's checked validator, binds the sample's boot-information
    address to the physical handoff block it independently admitted and
    records one exact-once entry artifact. The artifact is evidence, not
    permission to use a register, page table, cache state or processor later.

    Heap establishment cannot complete without this artifact. After the
    ordinary handoff, inventory, publication, machine-security, entropy,
    measurement and kernel-image checks have preserved their more exact
    ordering evidence, the terminal transition compares the artifact with
    the published processor family. RV64 also compares the hart identity
    carried in `a0` with the inventory's boot processor. AArch64 and x64 do
    not carry such an identity in their architectural entry registers, so
    their artifact does not invent one. On x64 the validator proves the
    loaded-image extents and handoff page are identity mapped. It does not
    require CR4 feature bits such as FSGSBASE or SMAP to be clear: those
    feature choices are owned by kernel entry code after the architectural
    handoff and are not part of the firmware contract.
    """#)

    DocText("Handoff processor hold").docHeading(1).tocID("entry-hold")
    DocText(#"""
    The firmware inventory answers which processors exist; it does not answer
    the kernel-entry half of the contract. Before composition may admit a
    startup controller, architecture code must already have converted fresh
    handoff-time evidence into the one secondary-processor hold artifact:
    PSCI power states on aarch64, authoritative startup-control state on x64
    or SBI HSM hart states on rv64. The artifact is architecture-tagged and
    carries the boot processor plus an immutable fingerprint of the complete
    inventory order it interrogated. Composition admission compares that tag,
    population and identity fingerprint with the inventory selected from the
    immutable handoff and records the artifact exactly once. Startup admission
    then refuses a missing artifact or a different boot processor before it
    writes even one mutable startup-state byte. A later drive can therefore
    never silently turn a machine whose secondaries were already running at
    handoff into apparently exact startup evidence.
    """#)

    DocText("Duplicate validation at processor scale").docHeading(1).tocID("duplicate-scale")
    DocText(#"""
    Firmware inventories are bounded by Tarwin's physical-processor ceiling, but
    even that bounded boot work must remain proportional to the inventory rather
    than compare every new processor with every earlier one. Firmware-table and
    device-tree discovery reuse otherwise internal words of their caller-owned
    output storage as a bounded open-addressed index while parsing, confirm every
    hash hit against the exact hardware or ACPI identity and clear the index
    before returning the inventory. Startup-controller admission cannot write
    the immutable inventory it is validating, so it uses fixed inline index
    storage sized for the architectural ceiling instead. Neither path allocates,
    scans pairwise, rehashes or treats a hash collision as duplicate evidence.

    The two identity namespaces remain distinct. A hardware identifier and an
    ACPI UID whose integers happen to be equal do not alias, while a repeated
    identity is refused with the inventory index and namespace-specific evidence
    even when the pair first appears thousands of entries apart. Firmware order
    is never reordered for indexing: the index is probe metadata only, and the
    published inventory remains exactly the order the firmware description
    presented.
    """#)

    DocText("Architecture mechanisms").docHeading(1).tocID("mechanisms")
    DocText(#"""
    x64 startup uses either INIT-SIPI-SIPI or the ACPI wakeup mailbox after
    trampoline admission. aarch64 uses PSCI CPU_ON through the discovered PSCI
    implementation. rv64 uses SBI HSM hart_start only after the HSM probe is
    admitted. Transport substitution, missing mechanism artifacts and entries
    outside the measured kernel image are refused before any doorbell or
    firmware call reaches the machine.
    """#)
  }
}
