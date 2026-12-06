// GPIO-backed chip selects in front of a single-select SPI controller.
//
// Board firmware can route each logical SPI chip select through its own GPIO
// line while the controller's one native frame strobe is not itself a device
// select. This composition owns the logical select boundary. It never turns
// the upstream controller into a multi-select device: every transfer is
// rewritten to the upstream's exact physical target while the one GPIO line
// firmware assigned to the logical select is asserted for the whole transfer.

import GPIOBus
import SPIBus
import Synchronization
import TarwinDeviceKit

/// Firmware evidence for one GPIO-backed SPI chip select.
///
/// `activeLow` is the electrical polarity of the GPIO line itself. For a
/// directly wired chip select it must agree with the target device's
/// `SPIChipSelectPolarity`; contradictory firmware is refused rather than
/// inverted a second time. The endpoint must already be the scoped owner of
/// exactly this line, including any pin-mux lease the platform requires.
public struct SPIGPIOSelectLine: Sendable {
  public let chipSelect: UInt16
  public let activeLow: Bool
  public let line: any GPIOLineEndpoint

  public init(chipSelect: UInt16, activeLow: Bool, line: any GPIOLineEndpoint) {
    self.chipSelect = chipSelect
    self.activeLow = activeLow
    self.line = line
  }

  var assertedHigh: Bool { !activeLow }
  var inactiveHigh: Bool { activeLow }
}

/// A serialized SPI controller implementation that adds exact GPIO-backed
/// logical chip selects to one upstream single-select controller.
///
/// Construction parks every select line inactive before the composed
/// controller can be published. A transfer validates the complete logical
/// transaction and the upstream target before any GPIO write, asserts only
/// the selected line, performs the upstream transfer, and then deselects it.
/// Failure of the deselect makes the composition terminal for later work:
/// the completed transfer's answer remains exact, but no later transfer may
/// pretend that ownership of the still-asserted line is known.
///
/// The upstream controller must not also be published independently. Doing so
/// would bypass the serialization boundary that keeps one logical select from
/// changing while another transfer is on the bus.
public final class SPIGPIOChipSelectController: SPIPreflightController {
  private struct State: Sendable {
    var selectOwnershipLost = false
  }

  private let upstream: any SPIPreflightController
  private let selections: [UInt16: SPIGPIOSelectLine]
  private let state: Mutex<State>

  /// The physical target presented to the upstream controller. The PL022 and
  /// comparable single-select controllers use select zero, asserted active
  /// low by their own frame strobe; devices are isolated by their GPIO lines.
  public static let upstreamChipSelect: UInt16 = 0

  /// Creates the composition and parks every line inactive. If construction
  /// fails, no upstream controller register has been touched and every line
  /// already configured was configured toward its inactive level; a line whose
  /// parking itself failed is not made safe by inference and the composition
  /// must not be published.
  public init(
    upstream: any SPIPreflightController, selectLines: [SPIGPIOSelectLine]
  ) throws(DriverError) {
    guard !selectLines.isEmpty else {
      throw DriverError.invalidRequest("GPIO chip-select evidence is empty")
    }
    var seen: Set<UInt16> = []
    for selection in selectLines {
      guard seen.insert(selection.chipSelect).inserted else {
        throw DriverError.firmwareRejected("two GPIO lines claim the same SPI chip select")
      }
    }
    for selection in selectLines {
      switch selection.line.configure(.output(high: selection.inactiveHigh)) {
      case .success: break
      case .failure(let error): throw error
      }
    }
    self.upstream = upstream
    selections = Dictionary(uniqueKeysWithValues: selectLines.map { ($0.chipSelect, $0) })
    state = Mutex(State())
  }

  private func selection(for target: SPITarget) -> Result<SPIGPIOSelectLine, DriverError> {
    guard let selection = selections[target.chipSelect] else {
      return .failure(.unsupported("firmware assigns no GPIO line to this SPI chip select"))
    }
    let targetActiveLow = target.chipSelectPolarity == .activeLow
    guard targetActiveLow == selection.activeLow else {
      return .failure(.firmwareRejected("SPI chip-select polarity contradicts its GPIO evidence"))
    }
    return .success(selection)
  }

  private func upstreamTarget(_ target: SPITarget) -> Result<SPITarget, DriverError> {
    guard let rewritten = SPITarget(
      chipSelect: Self.upstreamChipSelect, frameBits: target.frameBits, mode: target.mode,
      hertz: target.hertz, chipSelectPolarity: .activeLow)
    else { return .failure(.invalidRequest("SPI target cannot be represented upstream")) }
    return .success(rewritten)
  }

  /// Pure validation of the logical target and the rewritten upstream target.
  /// No GPIO line or controller register changes, so callers can use this as
  /// part of a write-nothing admission boundary.
  public func validateTarget(_ target: SPITarget) -> Result<Void, DriverError> {
    if case .failure(let error) = selection(for: target) { return .failure(error) }
    switch upstreamTarget(target) {
    case .failure(let error): return .failure(error)
    case .success(let rewritten): return upstream.validateTarget(rewritten)
    }
  }

  /// Performs one serialized transfer behind exactly one GPIO select line.
  /// Validation is complete before the line is asserted. The upstream result
  /// is returned even when deselection then fails, because the transfer itself
  /// is already exact; the failed deselection is terminal ownership evidence
  /// for subsequent admissions rather than a rewrite of that answer.
  public func transfer(
    to target: SPITarget, outgoing: [UInt16], additionalReadFrames: Int
  ) -> Result<[UInt16], DriverError> {
    if case .failure(let error) = SPITransactionValidation.validate(
      target: target, outgoing: outgoing, additionalReadFrames: additionalReadFrames)
    {
      return .failure(error)
    }
    let selected: SPIGPIOSelectLine
    switch selection(for: target) {
    case .failure(let error): return .failure(error)
    case .success(let line): selected = line
    }
    let rewritten: SPITarget
    switch upstreamTarget(target) {
    case .failure(let error): return .failure(error)
    case .success(let target): rewritten = target
    }
    if case .failure(let error) = upstream.validateTarget(rewritten) { return .failure(error) }

    return state.withLock { state in
      guard !state.selectOwnershipLost else { return .failure(.deviceRemoved) }
      if case .failure(let error) = selected.line.write(high: selected.assertedHigh) {
        return .failure(error)
      }
      let answer = upstream.transfer(
        to: rewritten, outgoing: outgoing, additionalReadFrames: additionalReadFrames)
      if case .failure = selected.line.write(high: selected.inactiveHigh) {
        state.selectOwnershipLost = true
      }
      return answer
    }
  }

  /// Whether a deselection failure has made later select ownership uncertain.
  /// This is diagnostic evidence only; transfer admission is the authoritative
  /// boundary and continues to fail closed while this is true.
  public var selectOwnershipLost: Bool {
    state.withLock { $0.selectOwnershipLost }
  }
}
