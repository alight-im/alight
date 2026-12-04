# tarwin-device/restart-paths

`TarwinDeviceRestartPaths` joins transparent driver restart (Tarwin §19.6,
decision TW-020) to the queues that hold the work: the block layer's
`PortBlockQueue` (`tarwin-block`) and the network stack's
`InterfaceTxQueue`, `InterfaceRxQueue` and `InterfaceRegistration`
(`tarwin-net`). It is separate from `tarwin-device/kernel` because both of
those packages depend on `tarwin-device`. Decisions DV-104 and DV-105.

## What a composing kernel does

1. Pin a `DeviceDataPaths` table (records and a power-of-two group index).
2. When a block queue or a hardware interface is created over a device,
   attach it under the device's IOMMU group with a name of the owner's
   choosing: `attachBlock(group:name:)`,
   `attachNetwork(group:name:receiveQueues:)`. Detach it when the queue is
   destroyed.
3. Conform a value to `DeviceDataPathMachine`: it hands out a queue by name
   under that queue's serialization, says whether the replacement driver
   has attached its rings, takes retired packets and reclaimed receive
   buffers, signals the stream gap, and receives the diagnostics and the
   restart report.
4. Pass `DeviceDataPathHardware(paths:machine:)` wherever
   `KernelDeviceRestarts` and `RestartTeardown` take a
   `DeviceRestartHardware`, and admit leases with
   `paths.budget(of: group)`.

## What happens to the work

| Step of §19.6 | Block queue | Interface |
|---|---|---|
| 2, driver failed | Stops publishing. Requests stay queued, in acceptance order; none completes. New requests are still accepted. | Transmit and receive queues stop. Unsent packets stay queued. |
| 3, replacement attached | New epoch; every unanswered request is scheduled again in order. `blockResumed` tells the owner to publish. | Packets the failed instance held finish as `inFlightLost` (TCP retransmits), receive buffers come back, queues and the interface move to a new epoch once. `networkResumed`. |
| 5, device removed; or DeviceKit gave up | Every operation gets its removed status; the queue refuses new work. `blockEnded` tells the owner to release them and destroy the queue. | Every packet finishes as `deviceRemoved`, buffers come back. `networkEnded`. |

A step that is asked again (the replacement has not attached yet, the
stream gap could not be signalled) does only what is left: each path has a
phase (`running`, `kept`, `ended`), so no queue moves two epochs for one
restart. A path attached while its device waits for a replacement is left
running; it has nothing the failed instance saw.

## Rules for the machine

Its functions run under the device lock (teardown), the restart table's
lock and the path table's lock, with preemption disabled. They must not
sleep, allocate, or call back into the device space, the restart table or
the path table. Lock order: device lock, restart lock, path table lock,
queue serialization. Code that holds a queue's serialization must
therefore not take the device lock: retire a block operation's DMA buffers
after letting the queue go.

## Cost

The paths of a group are found through a hash of the group. A restart
visits its own device's paths only. Inside one queue, `recover` walks that
queue's own slots (`tarwin-block`, `tarwin-net`).
`RestartPathBenchmarkTests` holds a whole restart and an
attach + budget + detach flat between 16 and 100,000 attached paths.

## Checks

```
nice -n 10 swift test -j 2 --filter RestartPathTests
nice -n 10 swift test -j 2 --filter RestartPathBenchmarkTests
./check-embedded.sh
```

`check-embedded.sh` compiles the module and everything it joins as
freestanding Embedded Swift with allocation disabled for aarch64, x64 and
rv64. Of `TarwinNet` it compiles the files that package's
`check-kernel-profile.sh` lists.

## Limits

- No linked kernel composes this yet; the tests drive the restart table
  and real queues on the host. On the aarch64 QEMU machine the conformance
  guest composes the block path with the registry, an SMMUv3 domain, the
  PCI function-level reset and the virtio block driver against QEMU's
  virtio-blk function (`device.restart-under-load`,
  `conformance/check-device-restart-guest.sh`); the driver instance there
  is an object of the image, not a process. The network path has no
  on-target run.
- The 500 ms and 1 s budgets are checked against the machine's clock by
  the restart table; restarts have been timed on the QEMU machine only,
  not on hardware.
- Display, audio and input restart (budgets in `DeviceRestartBudget`) have
  no path kind here; their gap is the stream signal of step 4.
