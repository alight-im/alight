import DocKit

/// Index of the DeviceKit and device-access documentation shard.
@DocPage(title: "Tarwin device subsystem", path: "tarwin/device")
enum TarwinDeviceDocumentationIndex {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText(#"""
        This shard explains the device subsystem as one ownership chain rather than as unrelated register, PCI, restart and hot-plug mechanisms. The central rule is that inventory, isolation, object lifetime, data-path replay and manager supervision all describe the same machine generation. When any one of them disagrees, the fail-closed answer is fencing or removal evidence, never a guessed continuation.
        """#)

        DocText("Pages").docHeading(1).tocID("pages")

        DocText(#"""
        Tarwin device access (`tarwin/device/access`) covers the authority chain from trusted enumeration through DeviceRoot, slots, registers, configuration space, interrupts and DMA.
        """#)

        DocText(#"""
        DeviceKit kernel side (`tarwin/device/kernel`) covers fixed-memory object ownership, ordered revocation, hot-plug publication and restart-aware kernel commit.
        """#)

        DocText(#"""
        Transparent driver restart (`tarwin/device/restart`) covers containment before replacement, restart-state handoff, budgets, diagnostics and the terminal meaning of device removal.
        """#)

        DocText(#"""
        Device hot-plug reconciliation (`tarwin/device/hotplug`) covers PCI Express slot control, resource assignment, kernel inventory reconciliation and DeviceKit's asynchronous batch closure.
        """#)

        DocText("Reading order").docHeading(1).tocID("reading-order")

        DocText(#"""
        Read access first, then the kernel side. Restart and hot-plug both depend on the lease epoch and revocation order described there; hot-plug additionally depends on the manager-side batch rules that prevent addition probes from overtaking removal retirement.
        """#)
    }
}
