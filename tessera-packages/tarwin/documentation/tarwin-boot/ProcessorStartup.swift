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

    DocText("Architecture mechanisms").docHeading(1).tocID("mechanisms")
    DocText(#"""
    x64 startup uses either INIT-SIPI-SIPI or the ACPI wakeup mailbox after
    trampoline admission. aarch64 uses PSCI CPU_ON through the discovered PSC
    implementation. rv64 uses SBI HSM hart_start only after the HSM probe is
    admitted. Transport substitution, missing mechanism artifacts and entries
    outside the measured kernel image are refused before any doorbell or
    firmware call reaches the machine.
    """#)
  }
}
