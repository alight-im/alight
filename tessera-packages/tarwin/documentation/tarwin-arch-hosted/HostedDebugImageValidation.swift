import DocKit

/// Conceptual contract of hosted debug-image validation: panic-time serial
/// and storage writers bound to real hosted UART and NVMe device behavior.
@DocPage(title: "Hosted debug-image validation", path: "tarwin/arch-hosted/debug-image")
enum HostedDebugImageValidation {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText(#"""
        A kernel debug image runs when the ordinary driver model is gone. Processors may be stopped, interrupts may be unusable and the storage driver process cannot be asked for one more I/O. Tarwin therefore gives the image polled device writers: small production drivers that take hardware over, use a bounded wait and complete one operation at a time. `TarwinArchHostedDebug` is the hosted validation boundary for those writers. It does not emulate a successful dump at the port; it connects tarwin-trace's production serial and NVMe implementations to the hosted machine's real UART, controller, IOMMU and medium state.
        """#)

        DocText("The serial line has one register file").docHeading(1).tocID("serial-one-register-file")

        DocText(#"""
        The debugger's 16550 line and the boot console use the same eight byte-wide device registers. The hosted conformance of `HostedSerialPort` to tarwin-trace's `DebugSerialRegisters` therefore performs no translation beyond naming the register access. Divisor-latch routing, FIFO depth, scratch-register identification, transmitter state, receiver overrun and wire order remain in the hosted UART model. A byte sent by the production `PolledSerial16550` leaves through the same transmitter and wire that the early-console validation already observes.
        """#)

        DocText(#"""
        This matters because panic-time serial use is exactly where a duplicate test register file hides defects. The production writer probes the scratch register, programs the divisor, enables and clears FIFOs and waits for the transmitter holding register. If any of those operations only appear to work because the adapter scripts them, the hosted evidence is worthless. In this port the adapter cannot make them work: it can only forward the access, and the device model decides the answer.
        """#)

        DocText("Storage is reset and polled through real queues").docHeading(1).tocID("storage-real-queues")

        DocText(#"""
        `HostedPolledDeviceAccess` interprets the opaque register addresses used by tarwin-trace's `PolledNvme` writer as addresses in one hosted MMIO mapping. Width, alignment, unmapped-device and removal behavior therefore come from the machine's device-memory path. The writer resets the hosted controller, programs admin queues in the reserved work area, identifies controller and namespace capabilities, creates interruptless I/O queues and issues writes and flushes one command at a time. The hosted controller executes those commands on machine time and reaches queue and data memory through the hosted IOMMU.
        """#)

        DocText(#"""
        The work area is the same coherent window shape used by production-driver validation: contiguous host memory paired with contiguous device-visible addresses. `hostedPolledWorkArea` exposes that pair directly as tarwin-trace's `PolledWorkArea`, so the writer does not maintain a shadow bus map. Queue entries, PRP lists and transfer buffers are bytes the controller truly reads or writes through DMA. Evidence that bytes appeared in the hosted namespace is therefore evidence of register programming, queue publication, PRP formation, completion processing and medium transfer together.
        """#)

        DocText("Bounded waits advance machine time").docHeading(1).tocID("bounded-waits-machine-time")

        DocText(#"""
        Polled drivers wait, but never without a bound. Their stall operation is part of the hardware boundary. On a manual-counter hosted machine the port converts the microsecond quantum exactly to nanoseconds and advances the machine counter, allowing enable transitions and command completions to become due. On a host-clocked machine it yields instead. The port never busy-spins as a substitute for time and never completes a command locally merely because the caller has waited long enough.
        """#)

        DocText(#"""
        This distinction keeps failure evidence meaningful. A controller that refuses a command, reports a fatal status or never publishes completion is still a failure of the production writer's bounded polling loop. Machine time only gives the device model the opportunity to do work; it does not decide the command result.
        """#)

        DocText("Teardown is quarantine ordered").docHeading(1).tocID("teardown-quarantine")

        DocText(#"""
        Debug storage validation uses the same ownership rule as the production NVMe validation composition. Once the writer has finished or terminally failed, the requester is detached before the register mapping is removed. Destruction of the coherent window then unmaps translation, invalidates domain and device caches and releases host memory in that order. The port does not treat a panic-time writer as exempt from DMA quarantine merely because the system is already failing.
        """#)

        DocText("Evidence boundary").docHeading(1).tocID("evidence-boundary")

        DocText(#"""
        The package tests prove serial transmit and receive behavior through the hosted UART, production `PolledNvme` writes and flushes through the hosted controller and medium, partition isolation, and namespace-scale independence: a write near the end of a large namespace takes the same machine-time path as one near the start of a small namespace because neither the writer nor controller scans unrelated blocks. The supplemental conformance row `hosted.trace.debug-image` carries the serial, write/flush, partition-isolation and teardown chain as hosted development evidence.
        """#)

        DocText(#"""
        Hosted evidence does not prove a physical UART's clock divisor, a PCI NVMe controller's reset timing, its power-loss behavior or the platform routing that makes a debug port reachable after a catastrophic reset. Those remain reference-hardware validation questions. What the hosted port does prove is that Tarwin's production debug-image code composes exactly with hardware-shaped device semantics rather than with a test-only success script.
        """#)
    }
}
