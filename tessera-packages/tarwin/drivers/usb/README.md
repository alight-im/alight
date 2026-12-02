# USB host: xHCI and the USB core

Regular Swift user-space driver. `UsbHost` is the generic xHCI driver, the
`UsbHost` family, and DeviceKit's USB core (DeviceKit.md section 10.2);
`UsbHID` binds USB HID interfaces to the bus-independent HID input driver
in `../input`.

## UsbHost

`XHCIController` takes the controller's register block, a DMA allocator and
a delay source. It takes the controller from firmware, resets and starts it,
and from then on `service()` (called on the controller's interrupt) returns

- bus events: a device `attached` with its validated descriptors, selected
  configuration, raw configuration bytes and the device and interface node
  descriptions (`usb.*` properties and stable identity from TarwinDeviceKit),
  a slot `detached`, or a connection `refused` with the reason;
- completions of submitted transfers, stamped with the controller's
  microframe counter.

The USB core resets ports (USB 2 reset, USB 3 warm reset when a link did not
train), addresses devices, reads and validates descriptors, picks the first
configuration that fits the port's power budget, configures endpoints and
runs hubs: hub descriptor, port power, status-change endpoint, per-port
reset, route strings, and transaction translators for low- and full-speed
devices below high-speed hubs. Removing a hub retracts everything below it
first.

Class drivers use the `UsbDevice` operations: `control`, `transfer` (waited
for), `submit` (completed through `service()`), `cancel`, `clearHalt`.
Transfers are bounded (`UsbHostLimits.transferBytes`) and refused before the
wire when the endpoint cannot carry them. A stall, transaction error or
babble halts the endpoint until `clearHalt`; the default control endpoint
recovers on its own. A waited transfer that times out is taken back from
the controller.

The controller and its event ring are untrusted: an event that names a
slot, endpoint or TRB the driver did not hand out is ignored, and every
offset the capability registers give is checked against the register block.

Not implemented: isochronous transfers, bulk streams, alternate interface
settings, link power management and selective suspend. An endpoint of
those kinds is configured in the controller but nothing drives it. The
`UsbDevice` family is offered as calls; a ring transport for class drivers
in other processes is not here.

## UsbHID

`UsbHIDInterface` finds an interface's HID class descriptor in the raw
configuration bytes. `UsbHIDTransport` implements `HIDTransport` with the
HID class requests, sending output reports through the interrupt-OUT
endpoint when the interface has one. `UsbHIDDriver` keeps one interrupt-IN
transfer outstanding and delivers each report to the Input ring with the
controller's frame time.

## Tests

`swift test --filter UsbHostTests`. `ControllerTests` drive QEMU's own xHCI
controller and USB device models (hub, keyboard, mouse, tablet, mass
storage) under the qtest accelerator, plugging devices and injecting input
through QMP; they need `qemu-system-x86_64` on `PATH` or named by
`TARWIN_QEMU_X64`, and skip when it is missing or built without qtest.
`testTransferCostStaysFlatAcrossRingWraps` is the benchmark.
`HostileControllerTests` feed bring-up arbitrary registers and memory.
QEMU's hub is a USB 1.1 hub, so USB 3 hubs and transaction translators are
written to the specifications but not exercised by these tests.
