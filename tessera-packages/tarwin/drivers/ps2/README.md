# PS2Input

The PC keyboard controller (8042) and the PS/2 keyboard and mouse behind
it, presented to the input service as HID devices (DeviceKit.md 13.2:
hardware that is not HID is translated to HID).

- `I8042Controller` brings the controller up through its granted I/O ports
  (`PS2PortBackend`), tests it, finds a keyboard or mouse on each port and
  sets it reporting; `poll()` returns the bytes waiting, with their port,
  when either physical port's interrupt fires. Active multiplexing on the
  auxiliary side is probed with the controller's loopback command. When a
  multiplexer answers, its four logical ports are independently enabled,
  addressed for output and reported as ports 2 through 5; they all share the
  second port's interrupt. Multiplexer error bytes become decoder overruns;
  controllers that set the error bit but leave valid data in the byte are
  assigned to the port that was delivering immediately before them, because
  some controllers report the wrong port in that case.
- `PS2HIDDriver` is one device: a `HIDInputDevice` over `PS2HIDTransport`
  plus the decoder for its bytes. Keyboards use scan code set 2 untranslated
  and report one bit per Keyboard/Keypad usage, so any number of held keys
  is reported; the multimedia, browser and application keys behind the
  extended prefix are independent Consumer controls, and sleep and wake are
  System controls, so several of them can be held with typing or
  with one another. Lights are the HID output report. Mice report five buttons,
  16-bit relative X and Y and a wheel; the wheel and five-button packet
  forms are switched on when the mouse has them. Synaptics touchpads are
  detected before the IntelliMouse forms: their sliced queries read the
  model, firmware, capabilities, resolution and coordinate range, absolute
  mode is selected with width reporting, high rate and firmware gestures
  off, and the six-byte new or old absolute packets become a native HID
  precision touchpad. Contacts carry pressure, palm width, positions with
  the sensor's Y axis inverted, the touch hysteresis the firmware expects,
  the clickpad and wired buttons, and the contact count. Advanced-gesture
  firmware's half-resolution packets supply the second contact; image
  sensors use their firmware finger count. A pointing stick behind the
  pad's pass-through port is probed before the pad leaves its relative
  mode, while the stick's answers still arrive bare: the probe is the
  directly attached mouse's own tunnelled through the pad — a reset,
  the wheel and five-button sample-rate sequences and the identity byte
  that says which packet form the stick took. Nothing answering is no
  stick: the capability is the pad's, and nothing need be plugged into
  it. The pad's mode byte names a four-byte client when the stick speaks
  one, and once absolute mode wraps everything the stick sends, one
  pass-through packet carries one whole guest packet — its first byte at
  position 1, second and third at positions 4 and 5, the fourth of a
  four-byte client at position 2. Those bytes are the stick's own mouse
  stream, never touchpad contacts: they feed a plain mouse decoder whose
  reports reach the input service on the stick's own ring, and the stick
  is published as a second input device behind the port. Sleep or a reset
  of a mouse-form device first reports every held mouse button up, so a
  stick button is not left down after the touchpad's contacts lift.
  Elantech touchpads are
  detected by their magic knock and firmware signature. Hardware version
  1 uses its fixed application-note range, registers 16 and 17 and its
  parity-checked four-byte packets; version 2 uses its firmware range
  rules, registers 16, 17 and 33 and its six-byte one- and two-contact
  packets; version 3 uses its queried range, register 16 and its head and
  tail packets, which carry one or two contacts; version 4 has its range,
  resolution and sensor-trace geometry queried, register 7 selects
  absolute mode, and its head, weighted-motion and status packets become
  a five-contact native HID precision touchpad. Earlier versions become
  precision touchpads with as many contacts as their packet form carries.
  Firmware with jumpy one-finger starts has its first two noisy reports
  dropped, debounce packets are ignored, and the broken version-3 module
  whose sample query marks absolute mode unusable remains a plain mouse.
  When firmware says the pad has an integrated trackpoint, the embedded
  trackpoint packets of hardware versions 3 and 4 are decoded as the
  nine-bit two's-complement relative movements they are: contradictory
  sign evidence and the encoding's out-of-range negative edge are dropped
  as firmware noise, while each sound packet becomes one standard
  three-button relative-mouse packet. That stream reaches the input
  service on the stick's own ring and node rather than being merged into
  or mistaken for touchpad input. Cypress touchpads are
  detected by the signature of their four-nibble extension-command
  identity query. Their firmware version decides whether the metrics
  answer can be trusted, geometry and pressure limits come from that
  answer or the common surface's defaults, absolute mode with pressure is
  selected and checked against the firmware's status answer, and the
  variable-length one- or two-position packets become a two-contact
  precision touchpad whose contact identities track nearest positions.
  The firmware's finger count is reported even when the packet carries
  fewer independent positions; a zero header is the one-byte release
  packet, a multi-finger tap in a button zone is not a wired click, and a
  header with the forbidden absolute-mode bit resynchronizes the decoder.
  A broken packet resynchronizes the decoder, and sleep or a device reset
  first reports every contact and button up. ALPS protocol versions 1
  through 8 are detected by their E6, E7 and EC reports, the model
  signature table and the command-mode firmware response. Versions 1 and 2
  have their tapping and absolute-mode knocks selected. Version 3's
  Pinnacle and Rushmore generations are distinguished, their trackstick
  registers are probed, a present stick is put in extended form through
  the register pass-through, and the generation's command-mode register
  writes select absolute packets; version 4 uses its register file and
  rate sequence, which selects the denser eight-byte packet form. Version
  5 reads its Dolphin electrode counts through the command-mode geometry
  query, derives its coordinate range and bitmap widths from them and
  selects absolute packets with its stream and rate sequence; version 6
  uses its monitor-mode register write. Version 8 selects its SS4 absolute
  form with its stream and rate sequence and lowers its noise-packet rate
  in register 0x001d. Version 7 reads its sensor pitch
  registers, writes its mode register and decodes the two positions of its
  TWO and MULTI packets, tracking contact identities by balanced position
  matching; its NEW discontinuity packets are ignored, its false-positive
  maximum second position is dropped, and a clickpad's button-area bits count
  contacts rather than becoming right and middle buttons. Bare pass-through
  PS/2 packets carry no touch data: their movement is never a touch, while
  on a DualPoint their button bits merge into the pad's because the
  hardware means them as the combined state of the stick's and the pad's
  buttons. The two version 2 models that interleave a stick packet into
  the middle of an absolute one when both are used at once are decoded
  through that form: the six ambiguous bytes are held until the byte after
  them proves the packet whole or inserted, and the inserted packet's
  touchpad half is reconstructed with its own buttons. Versions 1, 2 and 6
  become a one-contact
  precision touchpad with pressure; versions 3, 4 and 5 become two-contact
  ones, the exact position followed by the bounding-box corner their
  semi-multi-touch bitmaps give the second contact. Version 7 becomes a
  four-slot precision touchpad even though each packet positions at most
  two contacts, so balanced tracking can start a replacement contact in
  an unused slot instead of forcing it over a continuing contact. Version 4 spreads one
  bitmap over three packets and keeps the last whole bitmap in force
  while the next one assembles. Version 5's bitmap packet is one compressed
  palm image whose X profile runs opposite its sensor coordinates. Version
  7 carries no pressure; contact presence itself is the tip. The pressure
  hysteresis is the tip switch in versions 1, 2 and 6, while versions 3,
  4 and 5 use nonzero pressure as the contact itself. Versions 1, 2, 3, 5,
  6 and 7 keep the last position through a release; version 4 uses the
  position in the release packet. The hardware tap is the pressure
  the firmware means by it, a tap becoming a drag inserts the zero-pressure
  break the hardware omits, and a model's hardware wheel is its signed
  relative wheel field. Version 8's SS4 and SS4+ geometry, clickpad shape
  and DualPoint facts come from its one-time programmable rows and, when
  those do not name a stick, the 0x00d7 register. Its one-contact packets
  carry pressure, its two-contact packets start a two-packet sequence when
  three or more contacts follow, its MULTI packets supply positions three
  and four and the three-to-five-contact count, and positions without
  hardware identities are tracked across packets by balanced nearest
  matching. DualPoint stick movement packets are not contacts,
  though their shared button bits still reach the pad.
- A device that announces itself again (plugged in, or reset by a brown-out)
  is brought up again; held keys are released and lights put back. When it
  is no longer the same kind, `received` says `.replaced`.
- Power (DeviceKit.md 16): `suspend(wake:)` leaves the chosen ports' clocks
  and interrupts on so a key or movement wakes the system, and switches the
  others off; `resume()` keeps what the devices sent while waking, restores
  a controller or device that lost its settings, and reports ports whose
  device changed.

- `PS2ControllerDriver` is the DeviceKit driver (`Driver`, DeviceKit.md
  section 8.2) for the controller's node. `start` takes the I/O ports and
  both interrupts from `PS2DriverEnvironment` (the driver runtime's side),
  brings the controller up, publishes a child node for each device and
  registers the `Input` family on it; `interruptDelivered(port:)` moves the
  waiting bytes to the devices' rings and then completes the interrupt. A
  device that is unplugged or exchanged loses its node, and its endpoint
  answers `deviceRemoved` from then on; one plugged into an empty port gets
  a new node. `suspend` leaves the ports armed with `armWake` able to wake
  the system, and the interrupt that does is completed only after `resume`
  has delivered what was typed. Stopping switches both ports off and
  withdraws the children. `manifestEntry` is the driver's manifest entry.

Every wait on the hardware is bounded and no byte it sends can trap the
driver.

Not implemented: ALPS protocol versions 9 and later, and the Cypress or
ALPS pass-through pointing stick as a second device. On a DualPoint the
stick's movement is unserved while its buttons reach the pad as the
combined state the hardware means them to be; the Synaptics pass-through
stick and the Elantech integrated trackpoint are served as their own
devices, but a stick that appears or vanishes while its touchpad keeps its
identity is not noticed until the pad is next brought up.

## Tests

`swift test --filter PS2InputTests`. `DeviceTests` drive QEMU's own 8042,
keyboard and mouse under the qtest accelerator and skip when
`qemu-system-x86_64` (or `TARWIN_QEMU_X64`) has none; `FaultTests`,
`MouseTests` and the scripted active-multiplexing controller in `MuxTests`
need nothing. `DriverTests` run `PS2ControllerDriver` through a
`DriverContext` on both. `testKeyCostStaysFlat` and
`testInterruptCostStaysFlat` are the benchmarks.
