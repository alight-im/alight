import DocKit

/// DocKit conversion of `PD-045` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PD-045 — The EmbeddedController family (not among the families DeviceKit.md 10.3 names) is…", path: "tarwin/decisions/pd/pd-045-the-embeddedcontroller-family-not-among-the-families-66b1abc4")
enum DecisionPD045TheEmbeddedcontrollerFamilyNotAmongThe66B1ABC4 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The `EmbeddedController` family (not among the families DeviceKit.md 10.3 names) is offered by `drivers/acpi-ec` on a `PNP0C09` node: read and write of the controller's 256-byte address space, and `takeQueries`, the events raised since the last take, oldest first. The controller's event (a GPE, or an interrupt on hardware-reduced platforms) reaches the driver as the interrupt of its device slot. The driver holds a bounded number of events; beyond that they stay in the controller and the interrupt stays uncompleted until events are taken. A controller that claims an event and names none several times running has its interrupt left masked and keeps its address space. Every exchange with the controller is bounded in time; a run of more than one byte is wrapped in burst mode, and a controller that does not acknowledge burst mode is not asked again. When firmware says the controller is shared (`_GLK`), the process's environment takes firmware's global lock around every exchange. Across suspend the controller is left as it is and its events are read at resume. A memory-mapped controller is served through the same byte backend.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Sections 5.3 and 19 put platform devices behind user-space drivers and firmware methods behind the platform glue, but firmware's battery, lid, thermal and hot-key methods on a laptop read `EmbeddedControl` regions and are run from `_Qxx`, which need a driver that owns the controller. Whoever interprets AML is another process than the driver, so the family carries bytes and event numbers and no AML. Leaving the level-triggered interrupt uncompleted is the only flow control that neither drops events nor spins when the consumer is slow, and the same holds for a controller whose event bit never clears. Burst mode keeps the controller from interleaving its own work between the bytes of a multi-byte field. The controller is what wakes a laptop, so the driver must not quiesce it for sleep.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2496, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
