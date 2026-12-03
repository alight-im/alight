# UsbSerial

The generic class driver for USB serial functions (DeviceKit.md 10.2, 11.2
`Serial`): the Abstract Control Model of the USB communication class (CDC
PSTN 1.2), which is what development boards, modems, debug probes and
USB-to-serial adapters present when they need no vendor driver. Decisions
PD-073 to PD-077 record what the specifications leave open.

- `SerialPort` (its own target) is the `Serial` family as a driver registers
  it: `SerialPortDescription`, `SerialPortState` with its counters, the
  `SerialPortEndpoint` control interface, and the stream wire both sides of
  the port's ring pair speak (`SerialRequest`, `SerialEvent`): bytes inline
  in the records, line coding, control lines, break and drain as tagged
  requests with a reply each, and modem signals as events.
- `UsbSerialFunction` is one function as its configuration descriptor
  describes it: the communication interface, the data interface its Union
  (or Call Management) descriptor names with the setting that has the bulk
  pair, the notification endpoint and the ACM capabilities. Descriptors that
  leave out what the class requires describe no function.
- `UsbSerialDriver` is the driver of one function. It holds the client end
  of a `UsbDevice` ring session (`drivers/usb`, `UsbDeviceRing`) scoped to
  the function's interfaces and serves the driver end of the port's ring
  pair. `start()` brings the function up (lines lowered, line coding read,
  data setting selected); `service()` is one turn of its loop, to be called
  when either ring has news; it never waits. Bytes are held back, never
  dropped: a client that does not read keeps the receive transfers off the
  bus, and a device that does not take bytes keeps the client's requests in
  its ring. A line request takes effect after every byte written before it
  has reached the device. `suspend` takes the transfers off the bus and
  `resume` puts them back, bytes that were under way first.
- `UsbSerialNodeDriver` is the DeviceKit driver of the function's node:
  probe, start within a bring-up budget, the registered `Serial` endpoint,
  stop, suspend, resume and removal.
- `UsbSerialSimulation` is a Swift model of such an adapter for
  `UsbSimulation`'s controller: it checks every class request against the
  class's rules, journals line requests with how many bytes had arrived
  before each, and can stall, hold its output, burst input and raise
  SERIAL_STATE notifications split over packets.

## Tests

`tests/UsbSerialTests`: the wire, descriptor parsing, the driver against the
simulated adapter on a simulated xHCI controller, the node driver, and
`ScaleTests`, the benchmarks: bytes each way and line requests cost the same
after millions of bytes and thousands of requests as at the start.

    nice -n 10 swift test -j 2 --filter UsbSerialTests.DriverTests

## Not written

- A device that never answers a class control request holds that request
  for good after bring-up: ring control requests of a `UsbDevice` session
  have no time limit and an interface-scoped session may not cancel
  endpoint 0. The node driver's bring-up budget covers start; a time limit
  for ring control requests belongs in the USB core (`drivers/usb`).
- Remote wake on ring indicate or received bytes: the function is suspended
  with no wake armed.
- Vendor serial bridges that are not CDC ACM (FTDI, CP210x, CH34x, PL2303)
  and the other PSTN models.
- RS-485 direction control and hardware flow control settings, which ACM
  has no request for.
