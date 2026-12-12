# UsbSerial

The generic class driver for USB serial functions (DeviceKit.md 10.2, 11.2
`Serial`): the Abstract Control Model of the USB communication class (CDC
PSTN 1.2), which is what development boards, modems, debug probes and
USB-to-serial adapters present when they need no vendor driver, and the
bridge chips most adapters and boards are built on, which speak their
makers' requests instead: Silicon Labs CP210x, FTDI's single-port chips
(FT8U232AM, FT232B, FT232R, FT232H, FT-X and the single-port HP
generation), FTDI's
multi-port C, H, HP and automotive HA generations, WCH CH340/CH341,
Prolific's single-port PL2303 family and the multi-port PL2533/PL2543/
PL2565 family. Decisions PD-073 to PD-077 and
PD-114 to PD-117 record what the specifications leave open.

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
- `UsbSerialBridge` is the list of bridge chips by vendor and product, and
  `UsbSerialDialect` what a function is spoken to in. A bridge's function
  is its vendor-specific interface with a bulk pair. Line coding, control
  lines and bring-up are one list of control requests per dialect
  (`codingRequests`, `lineRequests`, `bringUp`), so the driver below is the
  same for all of them. A rate is set only when the chip's divisor comes
  within 3% of it, and a framing only when the chip has it; anything else
  is answered `unsupported` and the line stays. An FTDI chip's two status
  bytes at the head of every packet are taken out of the bytes and turned
  into modem signals and line errors; a CH34x tells its input lines on its
  interrupt endpoint. The CH34x identities hide two hardware variants:
  before the chip's version, serial mode or any baud-rate request the
  driver reads the break register; an answer proves the whole prescaler
  and break register, while a stall resolves the variant whose undivided
  clock exists only at the fastest prescaler and which has no break
  register. That variant's rates are encoded on the lower base clock the
  hardware requires, and its port does not claim a break it cannot send;
  lowering the baud rate to imitate one corrupts input while it stands,
  is not a break, and is never done. A CP210x does not tell them: the
  driver proves `GET_MDMSTS` as the port comes up, then asks for the modem
  status after each status-poll deadline and does not invent a change the
  samples do not show. A bridge that declines the request keeps its byte
  port without the signal capability.
  Prolific's multi-port PL256x chips keep the PL2303's class-shaped line
  coding and control-line requests, address every request to one port's
  interface, reset that port through their vendor UART-reset request as it
  opens, and take direct rates to 24 Mbit/s. FTDI's channelled generations
  (the FT2232C, FT2232H and FT4232H, the
  single-port FT232H with them, the FT2233HP/FT4233HP, FT2232HP/FT4232HP,
  FT233HP/FT232HP and the automotive FT4232HA) address every request to one
  port: the channel, one more than the port's interface number, is the
  index's low byte, and the divisor's bits 16 and up move to its high byte,
  where the older single-port chips have the divisor's bit 16 in the low
  bits and no channels at all. The HP chips' USB Power Delivery function is
  not serial traffic and is outside this driver. The original FT8U232AM
  divides with the legacy quarter- and half-step rounding. Its release 2.00
  is also the corrupted release of some FT232B chips that have no
  serial-number string, so such a chip is first asked for its latency
  timer: only the FT232B answers, and no baud-rate request is made before
  the probe has chosen the encoding.
- `UsbSerialDriver` is the driver of one function. A break on an ACM
  function is the class's SEND_BREAK, which the device times itself. A
  bridge chip instead holds the break until told to end it, so the
  driver is the timer: the hold begins when the chip takes the break-on
  control of its dialect (bit 14 of FTDI's data characteristics, CP210x
  SET_BREAK, a whole CH34x's break register with the transmitter held
  out of the line control so no byte in flight can end the hold early,
  the PL2303 family's class-shaped BREAK), a break of 0xffff stands until a
  break of zero, and any other length is certified against the driver's
  own deadline waits, so the line is held at least the milliseconds
  asked for and never less, however the CP210x status poll interleaves
  with the timing. A break asked while the line is already held goes on
  without a glitch, its length the new request's; a line-coding change
  rewrites the register the break bit stands in, so a hold in force is
  put back over the new framing and outlives the change. A chip that
  declines the break-on control answers the client with the refusal and
  holds nothing; one that declines a break of zero leaves the hold in
  place, still timed, so the autonomous end comes for it as before; and
  one that declines that autonomous end cannot be trusted — whether the
  line is still held is not known and every later byte may be more break
  rather than data — so the function ends. The second port of a CP2105
  answers no break request and does not claim the capability, nor does
  the limited CH34x variant whose probe proved it has no break register.
  The driver holds the client end
  of a `UsbDevice` ring session (`drivers/usb`, `UsbDeviceRing`) scoped to
  the function's interfaces and serves the driver end of the port's ring
  pair. `start()` brings the function up (lines lowered, line coding read,
  data setting selected); `service()` is one turn of its loop, to be called
  when either ring has news; byte flow never waits. A CP210x poll is the
  one timed part: `UsbSerialService.wait` asks the process for
  `deadlinePassed()` after `UsbSerialConfiguration.statusPollMilliseconds`,
  and zero disables the poll and the port's claim to report signals. Bytes
  are held back, never dropped: a client that does not read keeps the
  receive transfers off the bus, and a device that does not take bytes keeps
  the client's requests in
  its ring. A line request takes effect after every byte written before it
  has reached the device; one the device never answers is answered
  `failed` when the USB host's time limit takes it back, and the port goes
  on. `suspend` takes the transfers off the bus and
  `resume` puts them back, bytes that were under way first. A function
  whose configuration advertises remote wakeup is a wake source: bytes
  arriving on the line, or a modem line changing, resume a suspended
  device, and the driver's own restart of its transfers follows the
  device's wake rather than a later host resume. The driver declares the
  serial wake event, and the node is wake-capable when the function
  advertises it.
- `UsbSerialNodeDriver` is the DeviceKit driver of the function's node
  (the communication interface of an ACM function, the interface of a
  CP210x port, the device of an FTDI or CH34x chip, whose requests go to
  the device):
  probe, start within a bring-up budget, the registered `Serial` endpoint,
  stop, suspend, resume and removal. A multi-port FTDI chip is one driver
  of the device node with one port per vendor interface: each port has a
  session of its own on the device, since the chip's requests go to the
  device and an interface's session may not send them, and is registered
  on a child node the driver publishes for it. The chip's ports come up
  together inside the one bring-up budget, suspend and resume as one
  device, and a port is never answered from another port's line. The
  chip has the one environment deadline, so the node driver shares it
  out to the ports first come first served: a fire answers the one wait
  it was asked for and is delivered only to the port whose wait it was,
  never certifying toward another port's poll or break hold, so no port's
  hold ends early however the ports' timed work interleaves — one port's
  timing may cost the others lateness, never exactness.
  `SimulatedFTDIMulti` is the two-port FT2232C and FT2232H and the
  four-port FT4232H for the tests, checking every request's channel
  against the port it names.
- `UsbSerialSimulation` is a Swift model of such an adapter for
  `UsbSimulation`'s controller: it checks every class request against the
  class's rules, journals line requests with how many bytes had arrived
  before each, and can stall, hold its output, burst input and raise
  SERIAL_STATE notifications split over packets.
  `SimulatedCP210x` (one or two ports), `SimulatedFTDI` (the legacy
  FT8U232AM, full and high speed), `SimulatedCH340` (whole or the
  limited-prescaler, breakless variant), `SimulatedPL2303` and
  `SimulatedPL256X` (two or four ports) model the bridge chips
  from their makers' documents: each works out the line from the divisors
  and registers it is given, refuses bytes before it is brought up, and
  journals line changes the same way.

## Tests

`tests/UsbSerialTests`: the wire, descriptor parsing, the driver against the
simulated adapter on a simulated xHCI controller, the node driver, and
`BridgeTests` (every bridge chip through the driver and the node driver, with
its own benchmark of line changes and framed bytes), and
`ScaleTests`, the benchmarks: bytes each way and line requests cost the same
after millions of bytes and thousands of requests as at the start.

    nice -n 10 swift test -j 2 --filter UsbSerialTests.DriverTests

## Not written

- Bridges sold under another vendor and product than the chip maker's, and
  the other PSTN models.
- RS-485 direction control and hardware flow control settings, which ACM
  has no request for.
