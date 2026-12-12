# PCA9555 GPIO expander

The driver of the NXP PCA9555 and its register-compatible family: sixteen
general-purpose lines in two ports of eight behind one I2C device address,
the simplest of the I2C GPIO expanders that `drivers/gpio` leaves out of
the direct-memory controllers. `PCA9555Variant` is the family's register
geometry as far as the driver serves it: the sixteen-line chips
(`nxp,pca9555`, `nxp,pca9535`) carry their two ports in register pairs —
input at 0/1, output at 2/3, polarity inversion at 4/5 and configuration
at 6/7 — and the eight-line chips (`nxp,pca9554`, `nxp,pca9534`,
`nxp,pca9538`) carry one port in the same order at registers 0 through 3.
The geometries share the pin semantics, the power-on state and the
change-only interrupt output; what differs is which command bytes exist,
so a sample is one bus transaction on an eight-line chip and two on
sixteen, and a line past the width does not exist. Firmware describes the
chip as a child of its I2C controller with one of those compatibles; the
manager scopes the bus endpoint to the expander's own address, so the
driver never names one. It provides the `GPIO` family
(DeviceKit.md 10.3): a device wired to one of its lines — a card-detect
switch, a power key, a slow control line — uses it exactly as a line of a
memory-mapped controller.

- `PCA9555Lines` is the chip. Eight byte registers: input, output,
  polarity inversion and configuration pairs. The driver keeps what it
  programmed, so changing one line reads no register and everything can
  be written again after power loss; inversion is read at start and never
  changed because it is the board's evidence, not the driver's. Output
  levels are written before directions, so a pin never shows the opposite
  level for the time between two transactions. What the `GPIO` family
  asks of an interrupt — edges of one direction, levels, masking until
  the consumer completes — the chip cannot do: it has one change latch
  for all sixteen pins, no per-pin enable and no edge selection. The
  driver therefore keeps a snapshot of the input ports and diffs every
  sample against it. Two hardware truths are documented rather than
  hidden: an edge that rises and falls inside the interval between two
  samples is invisible because the chip latches nothing per pin, and
  every input-port read is part of the interrupt machine because the
  read is what clears the chip's INT — a consumer asking a line's level
  is answered from the same sample the diffing sees, never from a private
  read that would clear evidence the diffing has not taken. A level of
  the trigger's polarity that still holds when its consumer completes
  notifies again at once, because the chip has no latch that would bring
  it back; an edge seen while its line was masked is latched in software
  and notifies at completion, as the interrupt contract asks.
- `PCA9555Bus` is the family's implementation, and `PCA9555Driver` the
  DeviceKit `Driver`. The chip's open-drain INT output is taken as a
  level-low line of the GPIO controller firmware names, exactly as
  `drivers/i2c-hid` takes a touchpad's interrupt. Starting and stopping
  touch no pin, so lines firmware drives keep working until a consumer
  asks; suspending only stops serving, because the chip has nothing that
  silences it, and resuming writes the registers back and samples what
  moved while the system slept. `PCA9555Environment` is what the driver
  needs from the driver's process.
- `PCA9555Simulation` is the chip at the level of bus transactions: the
  registers, the pins' other side, the INT output's reference-level
  clearing, power loss, removal, and an oracle (`findings`: a read of the
  wrong length, a write to the read-only input register, a command byte
  that names no register).

## Evidence

Nothing here has run against hardware; no emulator available here models
this expander. The register semantics are the maker's datasheet's.
`tests/PCA9555GPIOTests` runs the lines and the family against the model:
directions and levels, the write-before-direction ordering, edge and
level triggers, masking, latching while masked, completion re-firing,
stray and unclaimed interrupt accounting, INT clearing on service and on
the pin's return, power loss and resume catch-up, removal, and
constant-cost operation over a hundred interrupt rounds. `VariantTests`
holds the eight-line geometry to the same model: the register map, the
absent second port and its command bytes, one-transaction samples, exact
startup and restore transaction counts, the interrupt machine unchanged,
and which compatible strings match which geometry.

## Not here

- The wider expander families with more ports or further registers (the
  PCAL variants' drive strength, pull and latch registers, the four-line
  and interrupt-masked derivatives), whose registers differ.
- A conformer of `PCA9555Environment`: the driver runtime that would
  supply it does not exist yet, as with the other GPIO controllers.
