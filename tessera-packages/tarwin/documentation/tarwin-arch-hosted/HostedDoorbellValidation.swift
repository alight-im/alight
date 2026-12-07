import DocKit

/// Conceptual contract of hosted doorbell validation: how tarwin-device's
/// designated doorbell grants become write-only user device mappings on the
/// hosted machine, and what the tests do and do not prove.
@DocPage(title: "Hosted doorbell validation", path: "tarwin/arch-hosted/device-doorbells")
enum HostedDoorbellValidation {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText(#"""
        A doorbell is the dangerous corner of user device access: a process may write one page of a device's registers without gaining the ability to read device state back. Tarwin therefore separates designation, admission and grant lifetime in tarwin-device from the machine operation that establishes a write-only, uncached, non-executable user mapping. `HostedDeviceDoorbells` is the hosted implementation of that machine edge.
        """#)

        DocText(#"""
        The port is intentionally thin. `KernelDeviceSpace` still checks that the caller is the driver, that the page was designated, that it is not busy and that grant records are revoked with the lease. The hosted adapter resolves only hardware facts: whether this machine can enforce write-only user device mappings, which hosted register object backs a physical aperture, which address space belongs to the client process object, and which virtual page in that client's doorbell window receives the mapping.
        """#)

        DocText("Composition facts").docHeading(1).tocID("composition-facts")

        DocText(#"""
        `HostedDoorbellWiring` holds two immutable kinds of evidence. The designation table is the exact set of node, aperture, offset and byte-count tuples trusted binding accepted. The aperture table maps physical device memory to the hosted register object and device offset. Apertures are sorted once and looked up by binary search; overlapping or malformed physical ranges are rejected when wiring is built rather than interpreted differently by each grant.
        """#)

        DocText(#"""
        Clients are registered by process-object koid with their `HostedAddressSpace` and the base of a doorbell window. A space of another hosted machine is refused: the controller, translation evidence and device model must all belong to one machine. The window has one page per fixed grant slot. This keeps installation bounded and deterministic: no virtual-address allocator runs under the device lock, and two grants cannot collide in a client even when they belong to different devices.
        """#)

        DocText("Write-only enforcement").docHeading(1).tocID("write-only-enforcement")

        DocText(#"""
        The adapter refuses every installation on a machine whose `offersWriteOnlyUserMappings` is false. This is required behavior, not caution. A doorbell page that can be read is not a doorbell grant in Tarwin's sense; it is a broader device-memory mapping the driver did not ask for and the kernel did not admit. Refusal leaves neither a hosted mapping nor grant metadata behind.
        """#)

        DocText(#"""
        Where write-only mappings exist, installation uses `HostedAddressSpace.mapDevice` with `.write` access and device-memory attributes. Tests then use the machine's execution paths as evidence: a naturally aligned store reaches the backing register object at the correct device offset, while a load faults without incrementing the machine's count of loads that leaked through non-write-only hardware.
        """#)

        DocText("Removal and process teardown").docHeading(1).tocID("removal-process-teardown")

        DocText(#"""
        Grant records key the exact lease node, group, epoch, client koid, physical page and byte count. A mismatched unmap removes nothing. A matching unmap calls `HostedAddressSpace.unmap`, which removes the device page before returning. The behavioral evidence is direct: a later user store faults and the device receives no access.
        """#)

        DocText(#"""
        A grant retains the exact address-space object it must unmap. Process deregistration therefore cannot strand a live mapping merely because the client lookup was removed first. If the address space itself has already been destroyed, removal is complete by the protocol's standard because the client can no longer reach the page; the hosted address-space destructor closes any device windows it still held.
        """#)

        DocText("Scale and evidence boundary").docHeading(1).tocID("scale-evidence-boundary")

        DocText(#"""
        Grant slots, physical-page lookup storage and client registration storage are reserved when the port is constructed. Installation and unmap do not grow them under the device lock. A full table refuses a new grant cleanly, and a released slot can be used again. The scale test exercises more than a hundred grants and prints per-grant install and unmap cost while asserting that all hosted device pages return.
        """#)

        DocText(#"""
        These tests prove the hosted composition edge: exact designation, write-only enforcement, aperture translation, tuple-exact teardown and bounded metadata. They do not prove a reference machine's uncached memory-type implementation, write-combining interactions, a real device's side effects for doorbell writes or the behavior of a malformed device that aliases several physical pages. Those remain hardware and emulator validation concerns.
        """#)
        DocText(#"""
        The supplemental conformance row `hosted.devices.doorbell-grants` proves the same boundary behaviorally: exact designation, write-only user access, a device-visible register write, stale-epoch non-destruction and exact unmapping.
        """#)
    }
}
