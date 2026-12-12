# PCF857x GPIO expander

The driver of the NXP PCF8574, PCF8574A and PCF8575: quasi-bidirectional
general-purpose lines behind one I2C device address, with one open-drain
interrupt output. These are the simplest I2C GPIO expanders in
`drivers/gpio`'s not-memory-mapped remainder. There is no command byte,
direction register or output-register read-back: the whole port is one
write image, and a read answers the pins as they are. The PCF8574 and
PCF8574A are the eight-line geometry; the PCF8574A's different slave
addresses are not a driver difference because the manager scopes the bus
endpoint to the address firmware named. The PCF8575 is sixteen lines in
two byte lanes, P07–P00 first and P17–P10 second, with write data
presented in two-byte pairs. `PCF857xVariant` is exactly that geometry
choice, made from `nxp,pcf8574`, `nxp,pcf8574a` or `nxp,pcf8575`.

A quasi-bidirectional pin has no push-pull output stage. Writing zero
turns on the pin's strong pull-down. Writing one turns the pull-down off;
after the short accelerator pulse the pin is held high only by the weak
current source, so the same written-one state is both an output-high and
the input state. An external driver can pull a written-one pin low, and a
read always answers the actual pin. The driver therefore keeps logical
directions itself: a GPIO input is a written-one pin its consumer may
listen to, and a GPIO output is the level its consumer asked for. An
output-high remains electrically weak, never the totem-pole high of the
PCA9555 family. Every latch write is the whole width of the chip, because
the chip has no smaller write.

The output latch cannot be read. At power-on it is all ones, but neither
the chip nor the bus can answer what a predecessor driver or firmware
wrote after that. The driver uses the power-on image as its initial
shadow and writes nothing at start-up, so merely probing the chip does
not glitch a pin; it cannot transparently preserve a predecessor's
output-low except across the driver instance itself. This is a hardware
fact, documented rather than hidden. Once the driver has written a line,
its shadow is exact, and power-loss restore writes the whole shadow back
before sampling what moved.

Interrupt evidence is shared with the data path more tightly than on the
register expanders. Any rising or falling edge of a pin whose latch is
written one asserts INT; the pin returning to its earlier level, a read,
or a write clears it. There is no per-pin enable, edge selection or
latch. The GPIO family's directional edges, levels and mask-until-complete
are therefore software evidence over snapshots, with the same two hardware
truths as the other expanders: a pulse wholly inside the interval between
two samples is invisible, and a consumer's read is part of the interrupt
machine. A write is part of it too. Before changing the latch the driver
samples and diffs the pins, then writes the new latch and reads the pins
after a repeated start in the same transfer. The first sample means the
write cannot silently clear evidence the diffing has not taken; the second
leaves the snapshot at the pins the write actually produced, including a
written-one pin pulled low by the board. Both transactions are constant
width; no operation scans or bit-bangs a line at a time.

- `PCF857xLines` is the chip. It owns the shadow latch, logical
  directions, snapshot, claims and diff machine. Interrupt claims are
  accepted only on logical inputs and only when the driver's INT wiring
  exists. Completion samples again because the chip cannot re-latch a
  level that still holds.
- `PCF857xBus` is the `GPIO` family endpoint, serialising the lines and
  draining notifications after every operation. `PCF857xDriver` matches
  the firmware compatibles, takes the scoped I2C endpoint and the INT
  line, registers the family, and implements stop, suspend, resume and
  removal. `PCF857xEnvironment` is what the driver needs from the
  driver's process.
- `PCF857xSimulation` is the chip at bus-transaction level: the weak
  written-one state and strong written-zero state, the board's side of
  every pin, byte order and repeated data bytes, read and write interrupt
  clearing, power loss, removal, and an oracle (`findings`: a transaction
  with no data, a sixteen-line write with an odd trailing byte, or the
  board driving high against the chip's strong low). The accelerator
  pull-up's sub-clock timing is not modelled; the driver and the GPIO
  contract are concerned with the steady pin levels it leaves behind.

## Evidence

`tests/PCF857xGPIOTests` runs the driver against the simulation. The
line tests hold the quasi-bidirectional stage to the datasheet: written
one is weak enough for the board to pull down, written zero is strong,
input reads are actual pins, output highs and inputs differ only in the
driver's logical ownership, writes preserve pending interrupt evidence,
interrupts diff exactly as the GPIO contract asks, restore rewrites the
shadow, and removal is terminal. The sixteen-line tests hold byte order,
repeated pair overwrite and the absent upper lines or odd trailing byte
to the datasheet shape. The driver tests put the node driver through
DeviceKit's probe, start, interrupt delivery, suspend/resume and stop
paths. Transaction counts are asserted where they are the evidence that
sampling, latch preservation and restore stay constant-cost.

## Not here

- The PCA857x/PCA967x and Maxim MAX732x relatives, whose quasi-
  bidirectional ports are similar but whose reset, pull-up and compatible
  evidence is not the evidence collected here.
- Internal pull-up strength control, acceleration control and output
  current limiting: the chips have no such programmable surface.
- A conformer of `PCF857xEnvironment`: the driver runtime that would
  supply it does not exist yet, as with the other GPIO controllers.
- Real hardware: nothing here has run against a physical PCF857x.
