import DocKit

/// Conceptual documentation for GPIO pin muxing behind pin controllers.
///
/// The page explains why GPIO line numbers and pin-controller pin numbers
/// are different evidence domains, how ownership excludes both state muxing
/// and duplicate GPIO use, and what the present pinctrl-single implementation
/// proves.
@DocPage(title: "GPIO pin muxing", path: "tarwin/drivers/pin-control-gpio")
enum PinControlGPIO {
  static let content: [DocNode] = DocContentBuilder.build {
    DocText(#"""
    A GPIO line is not automatically a package pin. On many SoCs the GPIO controller's line reaches the outside world only after a pin controller muxes that package pin away from a UART, SPI, PWM or other function. Treating the GPIO controller's line number as ownership of the physical pin would let two devices believe they own the same electrical signal. Tarwin therefore keeps the two evidence domains exact: firmware's GPIO specifier names a line on the GPIO controller, while the pin controller owns the numbered package pin and its function selector.
    """#)

    DocText("Range evidence").docHeading(1).tocID("range-evidence")

    DocText(#"""
    Device tree describes the relation in two parts. The GPIO controller's standard `gpio-ranges` property maps a span of its lines into the pin controller's local pin numbering. A `pinctrl-single` controller's own `pinctrl-single,gpio-range` property says which pins may become GPIO and which function selector performs that mux. Neither half may be guessed from the other. The platform composition must join them through firmware paths and phandles before a consumer's line endpoint is published.
    """#)

    DocText(#"""
    Overlapping `pinctrl-single` ranges are ordered firmware evidence: the first range covering a pin decides its GPIO function. A range outside the controller's pin numbering, an empty range or a GPIO function the function mask cannot hold is malformed firmware evidence. It is diagnosed and refused for requests rather than truncated into a partially correct mapping.
    """#)

    DocText("Ownership").docHeading(1).tocID("ownership")

    DocText(#"""
    Requesting GPIO is an ownership operation, not a convenience write. The pin controller first proves that the pin is covered by a valid range and is not held by a selected firmware state or an earlier GPIO request. Only then does it read and write the pin's own function field. A conflicting state selection is refused before any pin of that state is written. This preserves the same all-or-nothing ownership rule as ordinary pin-control states.
    """#)

    DocText(#"""
    Release is conservative. If the controller has a function for unused pins, the pin is parked there and the GPIO hold is cleared only after that write succeeds; otherwise the mux is left unchanged and ownership is cleared. A GPIO-held pin has no state encoding, so electrical configuration through a state is unsupported rather than silently applying another owner's configuration model.
    """#)

    DocText("Cost and evidence").docHeading(1).tocID("cost-evidence")

    DocText(#"""
    The pin-to-range relation is inverted once when the controller starts. A request is then an indexed lookup plus one read and one write of the pin's register or bit field; it never scans states or range history. The scale tests compare that exact register-access cost on small and sixty-thousand-pin controllers. Behavioral tests cover firmware-order overlap, duplicate requests, state conflicts, atomic write-nothing refusal, bit-per-mux packing, parking and invalid range diagnostics.
    """#)

    DocText("Positions and manager leases").docHeading(1).tocID("positions-leases")

    DocText(#"""
    A device tree `pinctrl-N` property is a position, not one state. It may name several state nodes below the same pin controller, and those states are simultaneous. The pin-control family therefore exposes batched ownership: the target list and complete replacement list are validated together, overlapping target states and unselected replacement states are refused before the first hardware-visible write or platform command, and pins shared by the old and new positions never pass through an unowned or parked interval.
    """#)

    DocText(#"""
    The platform registry composes that primitive into a consumer lease. It resolves every firmware phandle through the controller implementation before the lease exists, preserves positions which have no state on this controller as explicit release evidence, and selects either a numbered position or an exact `pinctrl-names` entry. A missing or ambiguous name is never resolved by guessing from order. Closing the lease releases the complete selected position and remains open when hardware reports failure; dropping an unclosed lease performs only a best-effort release because destruction cannot report that failure.
    """#)

    DocText(#"""
    The platform registry now exposes the standard `gpio-ranges` composition primitive: a scoped GPIO line can first acquire the package pin named by firmware's range mapping, and malformed range evidence fails closed instead of treating the GPIO line number as physical-pin evidence. DeviceKit runtime adoption of that primitive, physical-board behavior and vendor-specific pin-control interrupt wake masks remain outside this page's behavioral evidence; none is implied by the generic ownership contract.
    """#)
  }
}
