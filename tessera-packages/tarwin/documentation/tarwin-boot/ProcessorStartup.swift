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
    initialization, not merely a post-hoc overlap diagnosis. Admission is
    exact-once for a distinct backing artifact; re-admitting the same backing
    mutable-state memory and shape before its machine transition is idempotent
    because it is the same artifact. Startup drives, processor publication and machine-
    security activation require these mediated artifacts. A directly
    constructed controller or reduction can be useful evidence about its own
    buffers, but it is never composition authority for reaching the machine.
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
