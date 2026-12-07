import DocKit

/// Package-owned operator, validation and architecture contract converted from `tessera-packages/tarwin/tarwin-device/restart-paths/README.md`.
///
/// The conversion preserves the source prose, tables, links and command blocks as DocKit
/// markdown nodes, represents lower-level headings as typed DocKit headings and represents
/// the first markdown heading by the page title. No source statement is intentionally
/// summarised or dropped. The markdown original remains in the tree pending the
/// coordinated markdown-retirement migration; do not delete it in a conversion request.
@DocPage(title: "tarwin-device/restart-paths", path: "tarwin/device/restart-paths/operator-contract")
enum TarwinDeviceRestartPathsOperatorContract {
    static let content: [DocNode] = DocContentBuilder.build {
        DocMarkdown(#"""
        `TarwinDeviceRestartPaths` joins transparent driver restart (Tarwin §19.6,
        decision TW-020) to the paths that hold or observe the work: the block
        layer's `PortBlockQueue` (`tarwin-block`), the network stack's
        `InterfaceTxQueue`, `InterfaceRxQueue` and `InterfaceRegistration`
        (`tarwin-net`), and the display, audio and input stream services. It is
        separate from `tarwin-device/kernel` because the queue packages depend on
        `tarwin-device`. Decisions DV-104 and DV-105.
        """#)

        DocText("What a composing kernel does").docHeading(1).tocID("what-a-composing-kernel-does")

        DocMarkdown(#"""
        1. Pin a `DeviceDataPaths` table (records and a power-of-two group index).
        2. When a block queue, a hardware interface or a device's display/audio/
           input stream service is created over a device, attach it under the
           device's IOMMU group with a name of the owner's choosing:
           `attachBlock(group:name:)`, `attachNetwork(group:name:receiveQueues:)`,
           `attachStream(group:name:kind:)`. Detach it when the object is
           destroyed.
        3. Conform a value to `DeviceDataPathMachine`: it hands out a queue by name
           under that queue's serialization, says whether the replacement driver
           has attached its rings, takes retired packets and reclaimed receive
           buffers, signals the stream gap, ends stream service objects, and
           receives the diagnostics and the restart report. A machine that attaches
           stream services implements their terminal ending itself; the empty
           source-compatible default exists only for machines that attach none.
        4. Pass `DeviceDataPathHardware(paths:machine:)` wherever
           `KernelDeviceRestarts` and `RestartTeardown` take a
           `DeviceRestartHardware`, and admit leases with
           `paths.budget(of: group)`.
        """#)

        DocText("What happens to the work").docHeading(1).tocID("what-happens-to-the-work")

        DocMarkdown(#"""
        | Step of §19.6 | Block queue | Interface | Stream service |
        |---|---|---|---|
        | 2, driver failed | Stops publishing. Requests stay queued, in acceptance order; none completes. New requests are still accepted. | Transmit and receive queues stop. Unsent packets stay queued. | No queue operation is needed: the dead driver no longer consumes client buffers, and the path is kept for this restart generation. |
        | 3/4, replacement attached and the gap is signalled | New epoch; every unanswered request is scheduled again in order. `blockResumed` tells the owner to publish. | Packets the failed instance held finish as `inFlightLost` (TCP retransmits), receive buffers come back, queues and the interface move to a new epoch once. `networkResumed`. | Clients receive exactly one stream gap (`OVERRUN`) through the machine; when that signal is accepted the path runs again. |
        | 5, device removed; or DeviceKit gave up | Every operation gets its removed status; the queue refuses new work. `blockEnded` tells the owner to release them and destroy the queue. | Every packet finishes as `deviceRemoved`, buffers come back. `networkEnded`. | `streamEnded` tells the owner to complete client waits as removed, close the object and detach the path. |

        A step that is asked again (the replacement has not attached yet, the
        stream gap could not be signalled) does only what is left: each path has a
        phase (`running`, `kept`, `ended`), so no queue or stream service moves
        two epochs for one restart. A path attached while its device waits for a
        replacement is left running; it has nothing the failed instance saw.

        `budget(of:)` answers the shortest budget of the kinds behind a group —
        500 ms for block, 1 s for network, 250 ms for display and 100 ms for audio
        or input — or nil when no path is attached and the composition chooses by
        the device family.
        """#)

        DocText("Rules for the machine").docHeading(1).tocID("rules-for-the-machine")

        DocMarkdown(#"""
        Its functions run under the device lock (teardown), the restart table's
        lock and the path table's lock, with preemption disabled. They must not
        sleep, allocate, or call back into the device space, the restart table or
        the path table. Lock order: device lock, restart lock, path table lock,
        queue serialization. Code that holds a queue's serialization must
        therefore not take the device lock: retire a block operation's DMA buffers
        after letting the queue go.
        """#)

        DocText("Cost").docHeading(1).tocID("cost")

        DocMarkdown(#"""
        The paths of a group are found through a hash of the group. A restart
        visits its own device's paths only. Inside one queue, `recover` walks that
        queue's own slots (`tarwin-block`, `tarwin-net`).
        `RestartPathBenchmarkTests` holds a whole restart and an
        attach + budget + detach flat between 16 and 100,000 attached paths.
        """#)

        DocText("Checks").docHeading(1).tocID("checks")

        DocMarkdown(#"""
        ```
        nice -n 10 swift test -j 2 --filter RestartPathTests
        nice -n 10 swift test -j 2 --filter RestartPathBenchmarkTests
        ./check-embedded.sh
        ```

        `check-embedded.sh` compiles the module and everything it joins as
        freestanding Embedded Swift with allocation disabled for aarch64, x64 and
        rv64. Of `TarwinNet` it compiles the files that package's
        `check-kernel-profile.sh` lists.
        """#)

        DocText("Limits").docHeading(1).tocID("limits")

        DocMarkdown(#"""
        - No linked kernel composes this yet; the tests drive the restart table
          and real queues on the host. On the aarch64 QEMU machine the conformance
          guest composes the block path with the registry, an SMMUv3 domain, the
          PCI function-level reset and the virtio block driver against QEMU's
          virtio-blk function (`device.restart-under-load`,
          `conformance/check-device-restart-guest.sh`); the driver instance there
          is an object of the image, not a process. The network path has no
          on-target run.
        - The family budgets are checked against the machine's clock by the
          restart table; restarts have been timed on the QEMU machine only, not on
          hardware.
        - Stream-service paths are decision and ownership machinery. A composing
          kernel still has to connect `signalStreamGap` and `streamEnded` to the
          display, audio and input services that own the device ends; none of
          those paths has an on-target run.
        """#)

        // tarwin-operator-conversion-source-end
    }
}
