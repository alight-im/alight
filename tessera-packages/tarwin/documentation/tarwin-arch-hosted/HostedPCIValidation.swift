import DocKit

/// Conceptual contract of hosted PCI validation: tarwin-device's production
/// enumeration, power, reset and interrupt programming running over the hosted
/// machine's configuration, hot-plug and signal behavior.
@DocPage(title: "Hosted PCI validation", path: "tarwin/arch-hosted/pci")
enum HostedPCIValidation {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText(#"""
        PCI is where a validation machine most easily lies by omission. A model can answer configuration reads, yet still number buses in software, decode unreachable functions, complete slot power when a register is written or deliver MSI state without the interrupt remapping machinery beneath it. `TarwinArchHostedDevice` closes that boundary by conforming hosted configuration, reset, power, MSI and MSI-X edges to tarwin-device's production hardware protocols, then running tarwin-device's own sequencers over them.
        """#)

        DocText("Configuration reachability is evidence").docHeading(1).tocID("configuration-reachability")

        DocText(#"""
        The hosted hierarchy owns bus numbering and reachability. Functions answer only through buses that the ports above them were numbered for, absent functions read as all ones, and root-port or switch windows constrain where downstream memory can decode. `HostedPCIEnumeration` therefore does not reimplement discovery expectations beside the machine: tarwin-device's ECAM walk and function probing decide what exists, and the machine decides what configuration space could possibly answer.
        """#)

        DocText(#"""
        That separation makes hot plug behavioral rather than cosmetic. Insertion and removal change presence and link state in the model; surprise removal makes a card stop answering; a switched downstream bus appears only after the software-visible bridge programming makes it reachable. Enumeration results, isolation input and failure rows are consequences of those hardware facts.
        """#)

        DocText("Slot power is asynchronous hardware").docHeading(1).tocID("slot-power-asynchronous")

        DocText(#"""
        A write to a hot-plug slot-control register is a command even when the written value is unchanged. The command occupies the slot for the machine's slot-command time. Control bits change when written, but the power controller's output changes only when the command completes: a card losing power remains reachable while the command is still executing, and a card gaining power begins cold-reset recovery and link training when power is actuated, not when software merely queued the request.
        """#)

        DocText(#"""
        `HostedPCIDeviceControl` uses configuration reachability as the machine's own completion evidence. Power-off is complete once the function no longer answers configuration space; power-on is complete once the powered function has finished cold-reset recovery and answers again. The port reports uncertainty between those states rather than inventing a delay or declaring success at the register store. This preserves the section 19.6 distinction between a requested transition and completed downstream hardware behavior.
        """#)

        DocText("Reset and interrupts run the production sequencers").docHeading(1).tocID("reset-msi-production")

        DocText(#"""
        `HostedPCIResetBus`, `HostedPCIMsiConfig` and `HostedPCIMsiXTable` expose the exact register effects tarwin-device's reset and interrupt-programming sequencers expect. Function-level reset, secondary bus reset and D3hot-to-D0 recovery make state unreachable for the modelled recovery interval. MSI and MSI-X messages travel as message vectors under the function's interrupt-remapping slot, remain pending while masked and are observed through the machine's real interrupt-controller delivery path.
        """#)

        DocText("Evidence boundary").docHeading(1).tocID("evidence-boundary")

        DocText(#"""
        Hosted PCI evidence proves composition with the production algorithms: discovery ordering, power-state uncertainty, reset recovery, hot-plug command timing, interrupt programming and scale-independent indexed lookup. It does not prove a physical root complex's implementation-defined reset timings, errata, ACS behavior or reference-platform slot wiring. Those remain native architecture-port and acceptance evidence; hosted rows are development evidence under the `tarwin-hosted` identity only.
        """#)
    }
}
