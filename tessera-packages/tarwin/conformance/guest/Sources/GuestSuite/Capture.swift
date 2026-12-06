// The bytes one case leaves as its capture, and the small text vocabulary the
// suites build them from. A capture is raw target output: the controller's
// strict parsers decide what it proves, so nothing here knows a verdict.

public struct Capture {
  public private(set) var bytes: [UInt8] = []

  public init() {}

  public mutating func text(_ value: StaticString) {
    var index = 0
    while index < value.utf8CodeUnitCount {
      bytes.append(value.utf8Start[index])
      index &+= 1
    }
  }

  public mutating func text(_ value: [UInt8]) { bytes.append(contentsOf: value) }

  public mutating func byte(_ value: UInt8) { bytes.append(value) }

  public mutating func decimal(_ value: UInt64) {
    var digits = InlineArray<20, UInt8>(repeating: 0)
    var count = 0
    var rest = value
    repeat {
      digits[count] = UInt8(truncatingIfNeeded: rest % 10) &+ 48
      rest /= 10
      count &+= 1
    } while rest != 0
    while count > 0 {
      count &-= 1
      bytes.append(digits[count])
    }
  }

  public mutating func hex(_ value: UInt64) {
    var shift = 60
    while shift >= 0 {
      let nibble = UInt8(truncatingIfNeeded: value >> UInt64(shift)) & 0xf
      bytes.append(nibble < 10 ? nibble &+ 48 : nibble &+ 87)
      shift &-= 4
    }
  }

  /// `name<TAB>value<LF>`, the row shape of every health prefix.
  public mutating func row(_ name: StaticString, _ value: StaticString) {
    text(name)
    byte(9)
    text(value)
    byte(10)
  }

  public mutating func row(_ name: StaticString, _ value: UInt64) {
    text(name)
    byte(9)
    decimal(value)
    byte(10)
  }

  public mutating func row(_ name: StaticString, _ value: [UInt8]) {
    text(name)
    byte(9)
    text(value)
    byte(10)
  }

  /// A free-form observation line after a health prefix's terminator.
  public mutating func note(_ label: StaticString, _ value: UInt64) {
    text(label)
    byte(32)
    decimal(value)
    byte(10)
  }

  public mutating func note(_ label: StaticString) {
    text(label)
    byte(10)
  }
}

/// What a case is told about the run it is part of. The strict health
/// prefixes bind a capture to this collection, architecture and build.
public struct CaseContext {
  public let collection: [UInt8]
  public let architecture: StaticString
  public let build: StaticString
  public let key: [UInt8]
  /// Processors the machine was started with.
  public let machineProcessors: Int
  /// Processors available to run concurrent actors, the caller included.
  public let actors: Int
  public var capture = Capture()
  public private(set) var failed = false
  /// Set only by the case itself reaching the explicit end of its finite
  /// observation sequence; a wrapper reads it for the completion row.
  public private(set) var behaviorCompleted = false

  public init(
    collection: [UInt8], architecture: StaticString, build: StaticString, key: [UInt8],
    machineProcessors: Int, actors: Int
  ) {
    self.collection = collection
    self.architecture = architecture
    self.build = build
    self.key = key
    self.machineProcessors = machineProcessors
    self.actors = actors
  }

  /// Fails the case without adding to the capture, for cases whose capture
  /// has a fixed machine-readable prefix.
  public mutating func markFailed() { failed = true }

  /// The case's finite observation sequence reached its end. Merely
  /// returning from the case body is not evidence of completion: an early
  /// return on a failed prerequisite never calls this.
  public mutating func completeBehavior() { behaviorCompleted = true }

  /// Records one observation. A false observation fails the case and names
  /// itself in the capture; the case keeps running so one capture shows
  /// every observation that did not hold.
  @discardableResult
  public mutating func expect(_ holds: Bool, _ what: StaticString) -> Bool {
    capture.text(holds ? "ok " : "FAILED ")
    capture.text(what)
    capture.byte(10)
    if !holds { failed = true }
    return holds
  }

  public mutating func fail(_ what: StaticString) {
    capture.text("FAILED ")
    capture.text(what)
    capture.byte(10)
    failed = true
  }
}

/// One on-target conformance case: the acceptance-catalog key it answers and
/// the routine that exercises the kernel mechanism and writes the capture.
public struct GuestCase {
  public let key: StaticString
  public let run: (inout CaseContext) -> Void

  public init(_ key: StaticString, _ run: @escaping (inout CaseContext) -> Void) {
    self.key = key
    self.run = run
  }
}
