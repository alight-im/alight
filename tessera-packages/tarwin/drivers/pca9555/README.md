# PCA9555 GPIO expander

The driver of the NXP PCA9555 and its register-compatible family:
general-purpose lines behind one I2C device address, the simplest of the
I2C GPIO expanders that `drivers/gpio` leaves out of the direct-memory
controllers. `PCA9555Variant` is the family's register geometry as far
as the driver serves it: the sixteen-line chips (`nxp,pca9555`,
`nxp,pca9535`, `nxp,pca9539`) carry their two ports in register pairs —
input at 0/1, output at 2/3, polarity inversion at 4/5 and configuration
at 6/7 — and the eight-line chips (`nxp,pca9554`, `nxp,pca9534`,
`nxp,pca9538`, `nxp,pca9556`, `nxp,pca9557`) carry one port in the same
order at registers 0 through 3. Width is not the whole geometry: the
PCA9555 and PCA9554 keep the family's fixed weak pull-ups, while their
low-power PCA953x counterparts remove them, so the compatible chooses
the pin's undriven level as exactly as it chooses the register count.
The PCA9556/9557 are narrower still in function: no INT output, output
latches low at reset, inversion set on pins four through seven, and IO0
open-drain rather than push-pull. The four-line chips narrow that one
port: the PCA9537 (`nxp,pca9537`) has the family's change-only interrupt
output and floating inputs, while the PCA9536 (`nxp,pca9536`) has fixed
weak pull-ups and no interrupt output. On both, lines four and up do not
exist and the input register's unused upper bits read one. No GPIO
interrupt line is taken for any chip without that pin.

The agile chips are the PCAL9555A (`nxp,pcal9555a`), the translating
PCAL6416A (`nxp,pcal6416`) and the low-power PCAL9535A (`nxp,pcal9535`)
in sixteen lines, and PCAL6408A (`nxp,pcal6408`) in eight: the same base
registers with the same meanings, plus a second map at 40h through 4Fh —
drive strength, input latch, pull-up/pull-down enable and selection,
interrupt mask and status, output port configuration. The three
sixteen-line agile chips share the extended addresses; the one-port
PCAL6408A packs its one port's latch, pull, mask and status registers at
42h through 46h. The driver programs exactly the interrupt mask, because
the mask powers up with every pin masked and a chip served as a plain
PCA9555 would never interrupt at all. A pin's mask bit is clear exactly
while the pin has a claim, so an agile chip's INT asserts only for a
line somebody is listening to, and the start-up rewrite of the
all-masked image is restart transparency rather than anything a pin can
see. The agile input latch is left at its power-on disabled state: a
latched input register answers the value that initiated an interrupt
rather than the pin as it is, and the family's level triggers and reads
are the pin as it is, so the diff machine's documented truths are the
unlatched machine's on every variant alike.

One further power-on difference is the board's evidence rather than the
driver's: the PCAL9555A enables a weak pull-up on every pin, so an
undriven input reads high as it does on the pulled-up plain
PCA9555/9554 and PCA9536; the translating and low-power agile chips
power up with their pulls disconnected, and the low-power plain PCA953x
inputs float. Inversion itself differs too: a plain chip inverts the
Input port data it is handed even when that pin is configured as an
output, while the agile datasheets gate inversion to pins configured as
inputs. The geometries share the pin semantics and, on every chip that
has the pin, the change-only interrupt output; what differs is which
command bytes exist. A sample is one bus transaction on either width — a
one-port byte or a sixteen-line input pair — and a line past the width
does not exist. Firmware describes the chip as a child of its I2C
controller with one of those compatibles; the manager scopes the bus
endpoint to the expander's own address, so the driver never names one.
It provides the `GPIO` family (DeviceKit.md 10.3): a device wired to one
of its lines — a card-detect switch, a power key, a slow control line —
uses it exactly as a line of a memory-mapped controller.

- `PCA9555Lines` is the chip. The base byte registers are input, output,
  polarity inversion and configuration, in pairs on a sixteen-line chip
  and singly on the narrower ones. The driver keeps what it programmed,
  so changing one line reads no register and everything can be written
  again after power loss; inversion is read at start and never changed
  because it is the board's evidence, not the driver's. Output levels are
  written before directions, so a pin never shows the opposite level for
  the time between two transactions. What the `GPIO` family asks of an
  interrupt — edges of one direction, levels, masking until the consumer
  completes — a chip with an INT output cannot do: it has one change
  latch for the whole port width, no per-pin enable and no edge selection.
  The driver therefore keeps a snapshot of the input ports and diffs every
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
  registers — on the agile geometries the whole second map at its
  power-on defaults, the mask gating the interrupt output and the status
  register, and enabled pulls holding undriven inputs — the pins' other
  side, the
  INT output's reference-level clearing, power loss, removal, and an
  oracle (`findings`: a write to a read-only register, a command byte
  that names no register, or a transaction with no command byte).
  Sixteen-line register-pair transfers alternate between the pair's two
  registers exactly as the datasheets write; output configuration is the
  one unpaired agile register. The agile input
  latch's capture behavior is not modelled, because the driver never
  enables the latch.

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
the PCA955x fixed pull-ups against the floating low-power PCA953x inputs,
and which compatible strings match which geometry. `OpenDrainTests`
holds the PCA9556/9557 to theirs: the same sparse one-port map, the
low-output and high-half-inverted reset image, inversion of board
levels, IO0 releasing high and pulling low, the absent interrupt output,
the agile output-configuration register's portwise open-drain stage, and
exact startup and restore transaction counts. `FourLineTests` holds
the PCA9536 and PCA9537 to their makers' datasheets: the narrowed one-port
register map, absent upper lines and input bits reading one, the PCA9536's
fixed pull-ups and missing interrupt output, the PCA9537's unchanged
interrupt machine, exact startup and restore transaction counts, and the
oracle's refusal of command bytes neither chip has. `PairTests` holds
the sixteen-line register pairs to theirs: writes and reads alternating
from either half, input-pair reference clearing in byte order, extended
agile pairs, and unpaired output configuration. `PolarityTests` holds
the inversion difference: plain Input port inversion reaches an output-
configured pin's read-back and agile inversion does not. `PcalTests`
holds the agile geometry to its maker's datasheet: the extended register map and
its power-on defaults, the exact mask writes of start-up, claim,
release and power-loss restore, a masked pin's inability to assert INT
or answer in the status pair, masking the source de-asserting the line,
pulled-up undriven inputs, and the oracle's refusal of the bytes the
sparse map does not have. `PcalFloatingTests` holds the PCAL6416A
and PCAL6408A to theirs: the shared and packed extended addresses, pull
resistors disconnected at power-on and exact when programmed, the one-port
chip's single mask write at start-up and restore, the packed status
register, each sparse map's holes, and the PCAL9535A's identical
sixteen-line floating-pull geometry.

## Not here

- The wider expander families with more ports or further registers (the
  24- and 40-line chips and the interrupt-masked derivatives outside the
  PCAL geometries served here), whose registers differ. Of the agile map,
  everything the interrupt mask does not cover: the input latch
  (deliberately unused, above), the pull and drive-strength programming
  and the open-drain
  output configuration as a driver-programmed feature, which the `GPIO`
  family has no surface for (the simulation still models the stage), and
  the other agile chips (PCAL9554B and the TI TCAL drop-ins), whose
  power-on behavior this driver's evidence does not yet pin down.
- A conformer of `PCA9555Environment`: the driver runtime that would
  supply it does not exist yet, as with the other GPIO controllers.
