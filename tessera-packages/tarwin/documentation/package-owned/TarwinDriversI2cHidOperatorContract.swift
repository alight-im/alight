import DocKit

/// Package-owned operator, validation and architecture contract converted from `tessera-packages/tarwin/drivers/i2c-hid/README.md`.
///
/// The conversion preserves the source prose, tables, links and command blocks as DocKit
/// markdown nodes, represents lower-level headings as typed DocKit headings and represents
/// the first markdown heading by the page title. No source statement is intentionally
/// summarised or dropped. The markdown original remains in the tree pending the
/// coordinated markdown-retirement migration; do not delete it in a conversion request.
@DocPage(title: "I2CHID", path: "tarwin/drivers/i2c-hid/operator-contract")
enum TarwinDriversI2cHidOperatorContract {
    static let content: [DocNode] = DocContentBuilder.build {
        DocMarkdown(#"""
        The generic class driver for HID over I2C devices (DeviceKit.md 6.4 and
        13.2 item 1): the touchpads, touch screens, pens and keyboards of laptops
        and tablets that firmware describes as `PNP0C50` (ACPI) or `hid-over-i2c`
        (device tree). The device is presented to the input service through the
        bus-independent HID driver (`drivers/input`), so it gets the same report
        descriptor parsing, report checking and ring records as a USB one.

        - `I2CBus` is the `I2C` family (DeviceKit.md 10.3). For the driver of a
          device, `I2CDeviceEndpoint.transfer(write:readLength:)` is one transaction
          with the device the endpoint is scoped to; the driver gets it with
          `connect(node: provider, as: I2CFamily.self)`. A controller's driver
          registers an `I2CController`, which carries a transaction to any
          `I2CTarget` on its bus; `I2CScopedDevice` narrows one to the single
          address firmware gave a device.
        - `I2CHIDDescriptor` is the 30-byte HID descriptor of protocol 1.0, checked
          before anything in it is used. `I2CHIDTransport` is the protocol on the
          bus: RESET, SET_POWER, GET_REPORT, SET_REPORT, the output register, and
          the input read; it is the `HIDTransport` of `HIDInputDevice`.
        - `I2CHIDDevice` is one device: bring-up (HID descriptor, power on, reset,
          the wait for the reset to be acknowledged, report descriptor, native
          mode), then `interrupt(timestampNanoseconds:)` for each delivery of the
          device's interrupt: one read, one report to the ring. A device that
          resets itself is set up again (a precision touchpad goes back to
          reporting contacts). Input that cannot be read is counted; a run of it
          gets the device reset once, and a second run gets it given up, so a
          broken device cannot hold the driver in its interrupt.
        - `I2CHIDSensorDevice` is a sensor hub (DeviceKit.md 13.3): a device
          whose report descriptor is of the Sensors page is handed to
          `drivers/hid-sensors` instead, and the driver registers the `Sensors`
          family on the node with a ring to the sensor service (decision PD-071).
          On system sleep a hub with a sensor asked to wake the system stays on
          with only that sensor reporting; any other hub is switched off and put
          in its sleep state. `I2CHIDLink` is what both kinds share: the bring-up
          on the bus, the input read, and the recovery above.
        - `I2CHIDDriver` is the DeviceKit driver (`Driver`, DeviceKit.md 8.2) of the
          device's node. `I2CHIDEnvironment` is the driver runtime's side: the HID
          descriptor's register (function 1 of the device's `_DSM`, or
          `hid-descr-addr`), the interrupt, time, and the ring to the input
          service. The interrupt is one of the slot's own, or a line of a GPIO
          controller (`I2CHIDInterruptWiring`): the driver then connects to that
          controller's `GPIO` family (`drivers/gpio`), asks for the line as a
          level interrupt of firmware's polarity, takes over a claim a driver that
          died left on it, and gives the line back when it stops or fails to start. `start` registers the `Input` family on the node (`Sensors` for a hub). `suspend`
          puts the device in its sleep state, where it still interrupts; that
          interrupt is left masked and served by `resume`, so the touch or key that
          woke the system is not lost. `manifestEntry` is the manifest entry.
        - `I2CHIDSimulation` is a Swift model of a device at the level of bus
          transactions (DeviceKit.md 20.3): registers, requests, the interrupt
          line, reset timing, sleep, with hooks to make it lie, fall silent or
          disappear. It records as `findings` what a real device would answer with
          silence (a request before the reset is over, a malformed request, a read
          with nothing to read).

        Tests (`tests/I2CHIDTests`) run the shipped driver against the model:
        bring-up, reports, touchpad native mode, output and feature reports with
        report IDs above 14, hostile devices, the DeviceKit lifecycle, device-side
        fuzzing (DeviceKit.md 20.4), and `testReportCostStaysFlat`, which shows a
        report costs one bus transaction however many came before.
        `SensorHubTests` do the same for a hub: which family it gets, samples,
        sleep with and without a wake sensor, a hub that resets itself, stop,
        removal, a hub whose answers are damaged, and `testSampleCostStaysFlat`.
        `GPIOInterruptTests` put the shipped PL061 driver and its register model
        between the device's line and the driver.

            nice -n 10 swift test -j 2 --filter I2CHIDTests

        Not here: an I2C controller driver (`drivers/i2c-designware` is one), and the
        optional GET_IDLE, SET_IDLE, GET_PROTOCOL and SET_PROTOCOL requests, which
        the driver does not need.
        """#)

        // tarwin-operator-conversion-source-end
    }
}
