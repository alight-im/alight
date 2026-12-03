# HID input driver

Regular Swift user-space driver code for the `Input` family (DeviceKit.md
section 13.2). Every input device is presented as HID, so this package is the
bus-independent half of every input driver:

- `HIDReportDescriptor` parses a report descriptor (HID 1.11 section 6.2.2)
  into fields, collections and report shapes. Parsing is bounded
  (`HIDLimits`) and fail-closed: a malformed descriptor is refused whole.
- `HIDReport` and `HIDReportBuilder` read and build reports against a
  descriptor. Values outside a field's logical range are the null state.
- `InputReportWriter` puts reports on an A.4 ring unchanged, stamped with the
  caller's hardware or interrupt-time timestamp, fragmenting across records.
  It never blocks: a full ring drops the report whole and marks the next one.
  `InputReportReader` is the input service's side and validates every record.
- `HIDInputDevice` ties a bus binding (`HIDTransport`) to a ring: it fetches
  and validates the descriptor, publishes the `hid.*` node properties, checks
  each input report against the descriptor before delivery, and validates
  output and feature reports before they reach the device.

- `InputFamily` is the family a driver registers on an input device's node;
  its endpoint (`InputDeviceEndpoint`) gives the report descriptor and takes
  output and feature reports. Input reports never pass through it.

A bus binding implements `HIDTransport`; the USB binding ships with the USB
host driver. Drivers of
non-HID hardware translate to HID and use the same types.

Tests: `swift test --filter HIDInputTests`. `ThroughputTests` prints the
per-report and per-descriptor cost.
