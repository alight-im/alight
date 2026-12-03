// The `GPIO` family (DeviceKit.md section 10.3): general-purpose lines of a
// controller, as the controller's driver offers them and as the driver of a
// device wired to one sees it. The controller's driver registers a
// `GPIOController`; the manager hands a device's driver an endpoint for the
// one line firmware wired to that device, and nothing else on the
// controller.

import TarwinDeviceKit

public enum GPIODirection: Equatable, Sendable {
  case input
  /// Driven by the controller, starting at this level.
  case output(high: Bool)
}

/// What on an input line raises its interrupt.
public enum GPIOTrigger: Equatable, Sendable, CaseIterable {
  case risingEdge, fallingEdge, bothEdges, levelHigh, levelLow
}

/// One line, as the driver of the device wired to it sees it.
public protocol GPIOLineEndpoint: Sendable {
  /// Makes the line an input or an output. A line with an interrupt stays an
  /// input (`invalidRequest`).
  func configure(_ direction: GPIODirection) -> Result<Void, DriverError>
  /// The level on the line: what is driven onto an input, what the
  /// controller drives on an output.
  func read() -> Result<Bool, DriverError>
  /// Drives an output. `invalidRequest` on an input.
  func write(high: Bool) -> Result<Void, DriverError>
  /// The line as an interrupt, with the kernel's contract for one
  /// (DeviceKit.md section 9.2): `bind` names the port and key that get a
  /// notification when the trigger is met, the line is masked from that
  /// notification until `complete`, and a level that still holds then
  /// notifies again. The line has to be an input and can have one interrupt
  /// (`invalidRequest`); a trigger the controller cannot detect is
  /// `unsupported`. Give the result to an `InterruptSource`.
  func interrupt(trigger: GPIOTrigger) -> Result<any InterruptSourceBackend, DriverError>
  /// Gives the line's interrupt up: nothing is notified any more, and what
  /// `interrupt` returned stops working.
  func releaseInterrupt() -> Result<Void, DriverError>
}

/// A controller as its driver offers it: the same operations on any of its
/// lines, numbered from zero. A line that does not exist is
/// `invalidRequest`; `deviceRemoved` once the controller is gone.
public protocol GPIOController: Sendable {
  var lineCount: Int { get }
  func configure(line: Int, _ direction: GPIODirection) -> Result<Void, DriverError>
  func read(line: Int) -> Result<Bool, DriverError>
  func write(line: Int, high: Bool) -> Result<Void, DriverError>
  func interrupt(line: Int, trigger: GPIOTrigger) -> Result<any InterruptSourceBackend, DriverError>
  func releaseInterrupt(line: Int) -> Result<Void, DriverError>
}

/// The endpoint a device's driver gets: a controller, narrowed to the one
/// line firmware wired to the device. The manager makes it when it answers
/// `connect`; the holder can name no other line.
public struct GPIOScopedLine: GPIOLineEndpoint {
  private let controller: any GPIOController
  public let line: Int

  public init(controller: any GPIOController, line: Int) {
    self.controller = controller
    self.line = line
  }

  public func configure(_ direction: GPIODirection) -> Result<Void, DriverError> {
    controller.configure(line: line, direction)
  }
  public func read() -> Result<Bool, DriverError> { controller.read(line: line) }
  public func write(high: Bool) -> Result<Void, DriverError> {
    controller.write(line: line, high: high)
  }
  public func interrupt(trigger: GPIOTrigger) -> Result<any InterruptSourceBackend, DriverError> {
    controller.interrupt(line: line, trigger: trigger)
  }
  public func releaseInterrupt() -> Result<Void, DriverError> {
    controller.releaseInterrupt(line: line)
  }
}

public enum GPIOFamily: DeviceKitFamilyType {
  public static let familyName = "GPIO"
  public typealias Implementation = any GPIOController
  public typealias Client = any GPIOLineEndpoint
}
