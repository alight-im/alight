import DocKit

/// Package-owned operator, validation and architecture contract converted from `tessera-packages/tarwin/drivers/input/README.md`.
///
/// The conversion preserves the source prose, tables, links and command blocks as DocKit
/// markdown nodes, represents lower-level headings as typed DocKit headings and represents
/// the first markdown heading by the page title. No source statement is intentionally
/// summarised or dropped. The markdown original remains in the tree pending the
/// coordinated markdown-retirement migration; do not delete it in a conversion request.
@DocPage(title: "HID input driver", path: "tarwin/drivers/input/operator-contract")
enum TarwinDriversInputOperatorContract {
    static let content: [DocNode] = DocContentBuilder.build {
        DocMarkdown(#"""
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
        - `HIDDeviceKind` says what each application collection is. A precision
          touchpad or multi-touch screen powers up imitating a mouse;
          `HIDInputDevice` selects its native mode at bring-up (Input Mode, and for
          a touchpad surface and button reporting), changing only those controls of
          the feature reports that hold them, and `selectNativeMode()` does it again
          for a device that lost its settings. `nativeMode` says whether the device
          agreed; one that did not keeps working as the mouse it also declares. The
          node is named by what the device is (`primaryApplication`), not by that
          mouse.

        - `InputFamily` is the family a driver registers on an input device's node;
          its endpoint (`InputDeviceEndpoint`) gives the report descriptor and takes
          output and feature reports. Input reports never pass through it.

        A bus binding implements `HIDTransport`; the USB binding ships with the USB
        host driver. Drivers of
        non-HID hardware translate to HID and use the same types.

        Tests: `swift test --filter HIDInputTests`. `KindTests` are the conformance
        tests per kind of DeviceKit.md 13.2 item 4: a precision touchpad, a
        multi-touch screen with palm and contact data, a pen with pressure, tilt,
        rotation, hover and haptics, and a game controller with rumble and trigger
        effects, each run through the driver and the ring.
        `ThroughputTests` prints the per-report and per-descriptor cost and
        `testModeSelectionCostStaysFlat` that of mode selection.
        """#)

        // tarwin-operator-conversion-source-end
    }
}
