# UsbNetwork

The generic class driver for USB network adapters (DeviceKit.md 6.4,
Tarwin.md 21.4): functions of the Ethernet Control Model (CDC ECM 1.2) and
the Network Control Model (CDC NCM 1.0), which is what USB Ethernet
adapters, docks and tethered phones present when they need no vendor
driver. Decisions PD-057 to PD-060 record what the specifications leave
open.

- `UsbNetworkFunction` is one function as its configuration descriptor
  describes it: the communication interface, the data interface its Union
  descriptor names with the setting that has the bulk pair, the
  notification endpoint, and the Ethernet Networking and NCM descriptors.
  Descriptors that leave out what the class requires describe no function.
- `NetworkBlockParameters`, `NetworkBlockWriter` and `networkBlockFrames`
  are NCM's 16-bit transfer blocks: what the function says about its
  blocks, a block built from frames to those rules, and the frames of a
  received block, which is checked whole before anything in it is used.
- `UsbNetworkDriver` is the driver of one function. It holds the client end
  of a `UsbDevice` ring session (`drivers/usb`, `UsbDeviceRing`) scoped to
  the function's interfaces and serves the driver end of one network ring
  pair (`TarwinNetWire`). `start()` brings the function up: hardware
  address, idle setting, block parameters, frame-carrying setting, packet
  filter. `service()` is one turn of its loop, to be called when either
  ring has news; it never waits. Its result carries events (`ready` with
  the registration for the network stack, link and speed changes, failure,
  removal) and which peer to notify. `setFilter`, `suspend` and `resume`
  are the stack's and the power manager's requests.
- `UsbNetworkFrameMemory` is the frame memory the interface was granted, as
  the driver process has it pinned; the environment provides it.
- `UsbNetworkSimulation` is `SimulatedNetworkAdapter`, a model of an ECM or
  NCM adapter for the USB simulation (`drivers/usb`, `UsbSimulation`),
  written from the class specifications. It reports what the host did that
  they forbid.

## Tests

    nice -n 10 swift test -j 2 --filter UsbNetworkTests.DriverTests

`DriverTests` run the driver against the adapter model through the USB
driver's real ring session and the simulated xHCI controller; `BlockTests`
and `FunctionTests` cover framing and descriptors, with hostile input;
`ScaleTests` are the benchmarks: a frame costs the same after tens of
thousands as at the start, in both directions and both models.

## Not written

The DeviceKit `Driver` of the function's node (probe, start, stop and the
power transitions called by the manager, with the registration of the
`NetworkInterface` family) is not here yet: `UsbNetworkDriver` is the
function's whole behaviour between its two rings, and the process around it
has to open the session, map the rings and call `service()`. The 32-bit
NCM block format, frame check sequences in blocks, and waking the host on
network activity (nothing arms the function's remote wakeup, and the
manifest declares no wake event) are not implemented.
