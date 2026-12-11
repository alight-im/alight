# SPI drivers

The `SPI` family of DeviceKit.md section 10.3 and the ARM PrimeCell PL022
synchronous serial port as one controller implementing it. SPI is treated
as the full-duplex bus it is: one transaction clocks one input frame for
every output or padding frame while chip select remains asserted, and the
result preserves that exact frame order.

## SPIBus

`SPIBus` defines:

- `SPITarget`: chip-select index and assertion polarity,
  four-to-sixteen-bit frame width, Motorola clock polarity/phase and
  maximum clock rate.
- `SPIController`: a serialized whole-transaction interface.
- `SPIDeviceEndpoint` and `SPIScopedDevice`: the narrowed endpoint a device
  driver receives, unable to name another chip select, polarity, width,
  mode or rate.
- `SPIFamily`, whose implementation and client types are those controller
  and endpoint protocols.

Validation is part of the contract. Empty and overlong transactions, frame
values that do not fit the target width, and targets a controller cannot
serve are refused before chip select or any controller register changes.
Transactions are bounded by `SPILimits.framesPerTransfer`.

## PL022SPI

`PL022SPI` implements the family for the ARM PrimeCell PL022 in host mode:

- four through sixteen data bits per frame;
- all four Motorola SPI clock polarity/phase modes;
- the PL022 clock divider `input / (CPSDVSR * (SCR + 1))`, choosing the
  fastest established rate not above the target's maximum;
- serialized bounded polling of the eight-entry transmit and receive FIFOs;
- exact draining of one input frame per clocked frame, including trailing
  zero-padded read frames;
- write-nothing validation and deselection after success or failure;
- DeviceKit matching for `arm,pl022` and ACPI `ARMH0220`, registration of
  the `SPI` family, stop/removal/suspend/resume lifecycle handling and
  diagnostics.

The PL022 has one chip-select output, driven active low. Board routing
that assigns one GPIO line to each logical device is represented by
`SPIGPIOChipSelectController`: construction parks every line inactive,
each transfer rewrites the logical target to the upstream select, asserts
exactly the selected line and deselects it after success or failure. GPIO
and device polarity evidence must agree electrically; contradictory or
unsupported firmware evidence is refused before the first device-visible
write. A demultiplexer or expander whose lines are not one direct GPIO per
device still needs its own board control surface rather than invented chip
selects.
TI synchronous serial and Microwire frame formats are not Motorola SPI and
are deliberately not claimed as `SPI` support. Interrupt-driven and DMA
transfer engines are unnecessary for this synchronous family endpoint and
are not implemented; every wait is bounded so a broken controller cannot
hang a caller.

## PL022Simulation

`PL022Simulation` is a Swift register-level model with the peripheral end
of the wire. Its FIFO occupancy, loopback bit, receive-overrun avoidance,
status/interrupt derivation and exact rather than line-speed transfer
engine follow QEMU's independent PL022 model. It records device-hostile
access as findings and supports peripheral scripts that answer each clocked
frame. This proves byte/frame ordering, ownership and validation behavior;
it is not physical-signal, clock-accuracy or board-routing evidence.

## Tests

`PL022SPITests` cover full-duplex write-then-read ordering, per-target
width/mode programming, validation before device-visible writes, transfer
bounds, hardware divider behavior, suspension/removal refusal, scoped
endpoint identity, repeated-transfer fixed cost and absence of stale FIFO
answers. They are behavioral and parity-style model tests, not constant
snapshots. `PL022QEMUTests` drives the production transfer engine on the
APB PL022 of QEMU's stopped `mps2-an385` machine and drives the independent
model through the same randomized transaction stream; the PrimeCell
loopback bit makes the full-duplex input order-significant because the
board wires no peripheral behind that controller. Control, status,
interrupt and identity evidence is compared after every step. The tests
need `qemu-system-arm` on `PATH` or `TARWIN_QEMU_ARM`, and skip without it.

## Not implemented

- Peripheral-mode operation, TI synchronous serial format, Microwire
  format, interrupt-driven asynchronous completion and DMA. None is part of
  the presently implemented Motorola SPI host family surface.
- Board-level demultiplexers and expanders that are not one direct GPIO per
  device; these need their own exact firmware evidence and control surface.
