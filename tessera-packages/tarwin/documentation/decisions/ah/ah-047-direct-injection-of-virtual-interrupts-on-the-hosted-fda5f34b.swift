import DocKit

/// DocKit conversion of `AH-047` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AH-047 — Direct injection of virtual interrupts on the hosted virtualization hardware…", path: "tarwin/decisions/ah/ah-047-direct-injection-of-virtual-interrupts-on-the-hosted-fda5f34b")
enum DecisionAH047DirectInjectionOfVirtualInterruptsOnFDA5F34B {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Direct injection of virtual interrupts on the hosted virtualization hardware (`DirectInjection.swift`; sections 5.1, 18.2 item 3 and 23.4). A `HostedVirtualizationUnit` is made with or without it (`hasDirectInjection`), and with it `makeInterruptFile` gives a guest CPU a `HostedGuestInterruptFile` of up to 1,023 interrupts, numbered below the spurious number a guest reads for none. An interrupt is pending once, until the guest acknowledges it or the kernel withdraws it; there is no active state, so ending one is not reported and causes no maintenance exit. The guest takes list-register interrupts first, then the file's lowest-numbered pending, unmasked interrupt. The file is resident on a CPU exactly while that CPU is in the guest with it; `enter` is refused when the file is another machine's or resident elsewhere. A post or an unmask that makes an interrupt deliverable while the file is not resident raises the file's doorbell line, a wired line delivered as an edge like any other; an interrupt left pending when the guest leaves does not ring, so the kernel reads `hasDeliverable` after the exit and before blocking the guest CPU, and the post is ordered against the exit by the file's lock. A message vector remapped to a file (`routeMessageVector(slot:_:toGuest:interrupt:)`) posts there instead of interrupting a CPU: masked, the message stays latched in the vector; a message pending on a CPU moves with the vector, and the route is refused while the vector's last host delivery is in service; releasing the vector or routing it to a CPU ends the remapping
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 5.1 makes posted interrupts or AVIC mandatory on x64 and uses GICv4.1 where present, section 23.4 has the kernel's emulated controller use them, and section 34 tests device assignment. A kernel's controller emulation has to choose between list registers and the file, wake a blocked guest CPU from the doorbell without losing an interrupt that arrived as the guest left, and remap an assigned device's vectors; those are testable only against hardware that delivers without an exit. vLPIs, IMSIC interrupt files and posted-interrupt descriptors share the pending-once, no-exit shape modelled here; x64's in-service register and EOI exits are left to list registers. The doorbell follows GICv4.1 (raised for arrivals while not resident, pending-at-exit read by the kernel) because a ring for what the kernel has just seen would be a second interrupt for one event
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2055, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
