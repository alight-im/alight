import DocKit

/// Package-owned operator, validation and architecture contract converted from `tessera-packages/tarwin/drivers/hid-sensors/README.md`.
///
/// The conversion preserves the source prose, tables, links and command blocks as DocKit
/// markdown nodes, represents lower-level headings as typed DocKit headings and represents
/// the first markdown heading by the page title. No source statement is intentionally
/// summarised or dropped. The markdown original remains in the tree pending the
/// coordinated markdown-retirement migration; do not delete it in a conversion request.
@DocPage(title: "HID sensors", path: "tarwin/drivers/hid-sensors/operator-contract")
enum TarwinDriversHidSensorsOperatorContract {
    static let content: [DocNode] = DocContentBuilder.build {
        DocMarkdown(#"""
        The bus-independent driver of HID sensor hubs: devices whose report
        descriptor is of the Sensors usage page (0x20), as laptops and tablets
        carry behind HID over I2C or USB. It provides the `Sensors` family
        (DeviceKit.md 13.3) and is built on `drivers/input`'s HID parser and
        transport boundary, so any bus binding that can carry an input device can
        carry a hub.

        - `HIDSensorLayout` finds the sensors in a parsed report descriptor, once:
          for each, where its readings, state and time stamp are in its input
          report, where its properties are in its feature report, and what one
          count of each reading is in the sample's unit. A sensor of a kind the
          sensor service does not have, or with a reading in a unit the driver has
          no conversion for, is listed in `unserved` with the reason and is not
          offered. `describesSensors` tells a bus binding that a device is a hub
          and not an input device.
        - `HIDSensorHub` is the driver. Bring-up reads what each sensor declares
          (`SensorInfo`: range, resolution, shortest and longest interval, how
          long it can batch, whether it can wake the system) and switches every
          sensor off. `configure` sets a rate, a batching latency and wake for
          one sensor, changing only the fields the driver owns in the sensor's
          feature report, and returns what the sensor took (`SensorSetting`).
          `received` turns one input report into one sample; `suspend` leaves only
          the sensors asked to wake reporting, `resume` and `restore` put every
          request back, `quiesce` switches everything off.
        - `SensorSampleWriter` and `SensorSample` are the two ends of the samples'
          ring records. A full ring drops the newest sample and marks the loss on
          the next. `SensorSample` refuses any record that is not a sample.
        - `SensorsFamily` and `SensorHubEndpoint` are the family's control side.
        - `HIDSensorsSimulation` is a hub's report descriptor and reports
          (`SensorHubFixture`), for this package's tests and those of bus bindings.

        Kinds served: accelerometer, gyroscope, magnetometer, barometer, ambient
        light (illuminance), proximity (a range, or presence only), gravity,
        linear acceleration, step counter (a pedometer's count of steps since its
        reset), step detector, heart rate, hinge (the interior angle of a
        foldable's two panels), rotation vector (device orientation as a
        quaternion), orientation (the rotations of a three-axis inclinometer),
        significant motion, temperature and humidity.
        Samples are single-precision values in m/s², rad/s, µT, hPa, lux, cm, °C,
        percent, steps, beats a minute and radians; a hinge or tilt in degrees, as
        the usage tables write it, is radians here, as every angular quantity is.
        A step detector's sample is always one: the HID report carries the kind of
        footstep, while the service's kind carries only that a step was detected.
        A motion detector's false state is not a sample either: significant motion
        is the trigger, so each true report carries one and reports of the motion
        subsiding stay inside the driver.
        Temperatures in kelvin or degrees Fahrenheit are shifted into degrees
        Celsius at any unit
        exponent, and a resolution, being a width rather than a value, is scaled
        but never shifted. A step count in a unit that is not a plain count is
        not served, nor is a heart rate in an overridden unit: the usage tables
        do not allow one.

        A sensor that stamps its own samples has them placed on the system clock
        by those stamps, so the samples of a batch are as far apart as they were
        taken; a sample is never placed after its arrival nor before an earlier
        one of the same sensor.
        """#)

        DocText("Evidence").docHeading(1).tocID("evidence")

        DocMarkdown(#"""
        `tests/HIDSensorsTests/HubTests.swift` runs the driver against a simulated
        hub that holds feature reports as a device does and rounds intervals.
        `RingAndFuzzTests.swift` feeds the reader random records and the driver
        3,000 damaged descriptors with random feature and input reports.
        `ThroughputTests.swift` prints the cost of a report, a configuration and a
        bring-up, and checks that a report costs no more after a million others.

        The usage and unit numbers are those of HID Usage Tables 1.6's Sensors
        page. No emulator available here has a HID sensor hub, and no
        descriptor captured from a real one is in the tests: the fixture is
        written from the tables' own example layout. Nothing holds the driver to
        real hardware.
        """#)

        DocText("Not here").docHeading(1).tocID("not-here")

        DocMarkdown(#"""
        - The bus bindings: `drivers/i2c-hid` (`I2CHIDSensorDevice`) and
          `drivers/usb` (`UsbHIDSensorDriver`) hand a hub to this package and
          register `SensorsFamily`.
        - Activity and device-position sensors, orientation representations other
          than the rotation vector and three-axis inclinometer, and the colour
          channels of a light sensor.
        - The sensor service's side: permissions and rate limits for applications
          (DeviceKit.md 13.3 item 4).
        """#)

        // tarwin-operator-conversion-source-end
    }
}
