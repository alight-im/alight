# UsbCcid

The USB smart card reader class driver (CCID 1.1) and the `SmartCard`
family it registers (DeviceKit.md section 14.4): the path by which the
security service speaks to the cards in a reader's slots.

## Targets

- `SmartCardDevice`: the `SmartCard` family. One endpoint is one reader:
  `description` (identity, slots, whether APDUs of the extended lengths
  are carried), `state(slot:)` (what is in the slot, what the slot is
  doing, how many cards it has seen, how the last operation failed),
  `powerOn`, `powerOff`, `transmit` (a command APDU), `takeResponse` (its
  response APDU, once) and `cancel`. Nothing waits: the driver signals the
  client when a slot's state moved. The family is defined here, beside its
  first driver; readers on other buses implement the same endpoint.
- `UsbCcid`: `UsbCcidFunction` reads a CCID interface (class 0x0B) and its
  class descriptor from a configuration; `UsbCcidDriver` drives it over a
  `UsbDevice` ring session without ever waiting; `UsbCcidNodeDriver` is the
  DeviceKit driver of the interface's node. `SmartCardAnswerToReset`,
  `SmartCardCommand` and `SmartCardBlock` are the parts of ISO/IEC 7816-3
  and 7816-4 the driver needs.
- `UsbCcidSimulation`: `SimulatedCardReader` and `SimulatedSmartCard`, a
  reader and cards for tests written from the class specification and
  ISO/IEC 7816-3, which record every breach of their rules by the host.

## How a card is spoken to

At start the driver asks each slot what it holds. From then on the
reader's interrupt endpoint tells of cards coming and going; a reader
without one is asked again every `pollMilliseconds`.

`powerOn` powers and resets the card. A reader that does not choose the
voltage itself is given the lowest it has first and the next when the card
stays mute. The answer to reset says which protocol the card speaks. A
reader that sets itself to the card is asked what it chose
(GetParameters). Any other is negotiated with first where the card is in
negotiable mode (ISO/IEC 7816-3 section 9): it is offered T=1 when it
offers it, at the fastest speed its TA1 names, when either improves on
what the reset left in force. The card that takes the offer echoes it;
one that answers nothing or answers wrong keeps what the reset left. It
is then set to the protocol and speed in force (SetParameters), and a
T=1 card is told how large a block the reader takes. A card in specific
mode is never negotiated with, as the mode forbids it.

`transmit` carries a command APDU at the level the reader works at:

- Readers that take APDUs get the APDU, in pieces when it is longer than a
  message and the reader takes extended lengths.
- Readers that take protocol units get T=0 commands (GET RESPONSE and the
  corrected length are the driver's) or T=1 blocks (chaining, repeats of
  lost blocks, waiting time extensions, resynchronization).

One command is with the reader at a time, whichever slot it is for; slots
take turns. A command the reader does not answer within
`responseMilliseconds` is given up, and a reader that loses
`failureLimit` commands in a row is given up altogether.

`cancel` asks the reader to abort the command (the class request, then
the bulk message), takes the card's power and ends the exchange with
`cancelled`: what the card did with the command is not known.

## Tests

    nice -n 10 swift test -j 2 --filter UsbCcidTests.FunctionTests
    nice -n 10 swift test -j 2 --filter UsbCcidTests.DriverTests
    nice -n 10 swift test -j 2 --filter UsbCcidTests.NodeDriverTests
    nice -n 10 swift test -j 2 --filter UsbCcidTests.ScaleTests

`ScaleTests` is the benchmark: an exchange costs the same after twelve
thousand of them, an APDU costs in proportion to its length, and slots
with nothing to do cost an exchange nothing.

## Not written

- Readers that leave the card's single characters to the host (exchange
  level "character").
- PIN entry on the reader (Secure), Escape, Mechanical, the clock and data
  rate commands, and memory cards that speak no ISO/IEC 7816-3 protocol.
- APDUs of the extended lengths over T=0 (the card's ENVELOPE command is
  its client's to use).
