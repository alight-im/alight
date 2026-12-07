import DocKit

/// Conceptual contract of hosted device-interrupt validation: the boundary
/// between tarwin-device's interrupt objects and the hosted machine's wired
/// lines, message vectors and interrupt remapping.
@DocPage(title: "Hosted device-interrupt validation", path: "tarwin/arch-hosted/device-interrupts")
enum HostedDeviceInterruptValidation {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText(#"""
        Tarwin's device kernel owns the lifecycle of Interrupt objects, but it deliberately does not own controller or remapping facts. `DeviceInterruptHardware` is the narrow edge where a machine says how a wired line is routed, how message vectors are allocated and remapped for an isolation-group lease, and when a completed interrupt may be unmasked again. `TarwinArchHostedDevice` implements that edge over `HostedMachine` without moving device policy into the machine model.
        """#)

        DocText(#"""
        The port is evidence-bearing because both sides remain real. The kernel device space decides when an object is armed, delivered and completed. The hosted machine decides whether a line is pending, masked, in service, owned by a remapping slot and deliverable to a CPU. `HostedDeviceInterrupts` is only the adapter between those exact semantics; tests that bypass either side would prove much less.
        """#)

        DocText("Wiring is composition data").docHeading(1).tocID("wiring-composition-data")

        DocText(#"""
        Board wiring is not discovered by scanning the interrupt pool. A composition supplies `HostedDeviceInterruptWiring`: the device node and interrupt-table index of each wired source, its physical hosted line, target CPU, trigger and delivery class; the interrupt-remapping slot of each device node; and the CPU placement of driver processes. The tables are fixed when the adapter is constructed. Interrupt operations then perform dictionary lookups, not enumeration or unbounded scans.
        """#)

        DocText(#"""
        Malformed or absent wiring is never guessed. A wired interrupt index with no board line stays masked because there is no honest machine operation for it. A node without a remapping slot cannot allocate message vectors. Duplicate source identities and duplicate physical lines are rejected while the wiring is built rather than allowing the first ambiguous delivery to choose a meaning.
        """#)

        DocText("Vectors are born masked").docHeading(1).tocID("vectors-born-masked")

        DocText(#"""
        `allocateVectors` allocates the machine's message vectors all-or-nothing under the device node's remapping slot and the driver process's target CPU. `HostedMachine.allocateMessageVectors` leaves vectors routable but unmasked, while the device-kernel protocol requires newly allocated vectors to remain masked. The port therefore masks every vector before returning success. If any part of that transition fails, the machine allocation is released before false is returned.
        """#)

        DocText(#"""
        The adapter records vector ownership by lease and interrupt ordinal. This matters because ordinal numbers are the device contract, while hosted vector line numbers are controller state. A device whose first runtime vector is ordinal two can unmask ordinal two without knowing which physical message-vector line the machine assigned. Release uses the lease's epoch as part of the key, so a recycled device node cannot inherit vectors or routes from an earlier lease.
        """#)

        DocText("Acknowledgement and completion are distinct").docHeading(1).tocID("acknowledgement-completion")

        DocText(#"""
        Hosted line delivery already acknowledges and masks the interrupt. That models the controller state, but it is not interrupt completion. A composition calls `acknowledgeAndMask(_:)` inside the acknowledgement closure passed to `KernelDeviceSpace.deliver`; the adapter records the machine delivery sequence. Only a later protocol `unmask`, made by the device space when the interrupt object is armed or completed, completes that sequence through `HostedMachine.completeLine`.
        """#)

        DocText(#"""
        Sequence checking is the important hardware behavior. If a driver is restarted or a delivery is retired, a completion belonging to the old delivery must not unmask a later one. The hosted machine enforces this rule because the adapter passes the exact sequence it recorded rather than an unqualified line number. Interrupts raised while the line is in service remain latched and collapse according to the machine's line semantics; they do not create extra object deliveries.
        """#)

        DocText("Reverse routing").docHeading(1).tocID("reverse-routing")

        DocText(#"""
        A machine interrupt handler receives a hardware line, while `KernelDeviceSpace.deliver` needs the kernel-device route. The adapter maintains that reverse association when a line is armed and exposes `route(forHardwareLine:)`. This is not a parallel interrupt-object implementation: it records only the hardware-line-to-route fact needed at the controller boundary. Object state, signal bits and lease revocation remain in tarwin-device.
        """#)

        DocText("Scale and evidence boundary").docHeading(1).tocID("scale-evidence-boundary")

        DocText(#"""
        Allocation metadata is bounded by a composition-selected capacity whose storage is reserved when the port is constructed. Exceeding the limit refuses the allocation instead of growing memory while the device lock is held. Batch allocation, ordinal lookup, unmask and release are proportional to the vectors in that batch. The scale test exercises hundreds of independent device leases and prints per-batch allocation and release cost; its behavioral assertion is that every vector returns to the hosted pool.
        """#)

        DocText(#"""
        These tests are strong host-development evidence. They prove masked allocation, exact-sequence completion, wired-line routing, remapping ownership, epoch-keyed release and reverse-route hygiene against the same machine model other hosted architecture tests use. They do not prove a physical interrupt controller's reordering, MSI-X table implementation, processor interrupt prioritization or device-specific acknowledgement side effects. Those remain reference-hardware and emulator acceptance concerns.
        """#)
        DocText(#"""
        The supplemental conformance row `hosted.devices.interrupt-controller` executes the vector lifecycle end to end: vectors born masked, acknowledgement held behind the machine mask, sequence-exact completion and withdrawal of reverse routing when the lease releases its vectors.
        """#)
    }
}
