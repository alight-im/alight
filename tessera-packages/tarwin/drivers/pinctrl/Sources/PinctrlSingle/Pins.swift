// The controller's pins and states: what each state writes, which state
// holds which pin, and the registers.
//
// Nothing is written until a state is selected, so what firmware set up
// stays as it is. An operation on a state reads and writes each of its
// pins' registers once, and one on a pin its own register, whatever the
// number of pins and states the controller has.

import PlatformServices
import TarwinDeviceKit

public struct PinctrlSingleCounters: Equatable, Sendable {
  public var selections = 0
  public var releases = 0
  public var refusedSelections = 0
  public var gpioRequests = 0
  public var gpioReleases = 0
  public var refusedGPIORequests = 0
  public var restoredRegisters = 0
}

struct PinctrlSinglePins: Sendable {
  /// A pin's part of a state: the bits of its register that take `value`.
  struct Setting: Sendable {
    let pin: Int
    let register: UInt64
    let mask: UInt32
    let value: UInt32
  }
  struct Encoding: Sendable {
    var pullUp: PinctrlSingleSwitch?
    var pullDown: PinctrlSingleSwitch?
    var inputSchmitt: PinctrlSingleSwitch?
    var driveStrength: UInt32?
    var slewRate: UInt32?
    var lowPowerMode: UInt32?
  }
  struct State: Sendable {
    let name: String
    let handle: UInt32?
    let settings: [Setting]
    let pins: [Int]
    let encoding: Encoding
    let configuration: PinConfiguration
    var selected = false
  }
  /// One valid firmware GPIO range, already converted into pin numbers.
  struct GPIORange: Sendable {
    let name: String
    let pinBase: Int
    let pinCount: Int
    let gpioFunction: UInt32
  }

  private let backend: any MmioRegisterBackend
  private let width: MmioAccessWidth
  private let bytes: UInt64
  private let functionMask: UInt32
  private let functionOff: UInt32?
  /// Pins in one register, and the bits each takes; one and the whole
  /// register without `bit-per-mux`.
  private let perRegister: Int
  private let fieldBits: Int
  private let bitPerMux: Bool
  let pinCount: Int
  private(set) var states: [State] = []
  private var byHandle: [UInt32: Int] = [:]
  /// The GPIO range that owns each pin, first in firmware order when
  /// ranges overlap. Building the inversion once keeps a request indexed
  /// rather than a scan over range history.
  private var gpioRangeByPin: [Int: GPIORange] = [:]
  /// Owners of pins. State indexes are nonnegative; `gpioHolder` is the
  /// one owner that is not a state.
  private var holders: [Int: Int] = [:]
  /// Every register, kept while the controller is without power.
  private var saved: [UInt32]?
  private(set) var counters = PinctrlSingleCounters()
  /// States and GPIO ranges of the description that are not offered, with why.
  private(set) var diagnostics: [String] = []

  /// The owner value of a pin held for GPIO. State indexes are nonnegative,
  /// so this sentinel cannot be mistaken for one.
  private static let gpioHolder = -1

  init(
    backend: any MmioRegisterBackend, description: PinctrlSingleDescription
  ) throws(DriverError) {
    self.backend = backend
    switch description.registerWidth {
    case 8: width = .u8
    case 16: width = .u16
    case 32: width = .u32
    default:
      throw .unsupported("registers of \(description.registerWidth) bits")
    }
    bytes = width.rawValue
    let registerBits = Int(bytes) * 8
    let all = registerBits == 32 ? UInt32.max : (UInt32(1) << UInt32(registerBits)) - 1
    functionMask = description.functionMask
    guard functionMask != 0, functionMask & ~all == 0 else {
      throw .unsupported("function mask does not fit the register")
    }
    bitPerMux = description.bitPerMux
    if bitPerMux {
      fieldBits = 32 - functionMask.leadingZeroBitCount
      guard registerBits % fieldBits == 0 else {
        throw .unsupported("a register does not hold a whole number of pins")
      }
      perRegister = registerBits / fieldBits
      if let off = description.functionOff, off > functionMask {
        throw .unsupported("function-off does not fit a pin's field")
      }
    } else {
      fieldBits = registerBits
      perRegister = 1
      if let off = description.functionOff,
        off > functionMask >> UInt32(functionMask.trailingZeroBitCount)
      {
        throw .unsupported("function-off does not fit the function mask")
      }
    }
    functionOff = description.functionOff
    let registers = backend.byteCount / bytes
    guard registers > 0, registers <= UInt64(Int32.max) else {
      throw .unsupported("register block of \(backend.byteCount) bytes")
    }
    pinCount = Int(registers) * perRegister

    // GPIO ranges are validated against the real pin numbering before any
    // request can arrive. Malformed ranges are exact diagnostics rather than
    // partially usable evidence; overlaps resolve to the first firmware
    // range, which is the binding's ordering rule.
    for raw in description.gpioRanges {
      let end = UInt64(raw.pinBase) + UInt64(raw.pinCount)
      // Linux writes the binding's value directly under the whole-register
      // function mask. With bit-per-mux it is the selector within one pin's
      // field and is shifted to that pin's field instead.
      let functionFits = bitPerMux
        ? raw.gpioFunction <= functionMask : raw.gpioFunction & ~functionMask == 0
      guard raw.pinCount != 0, end <= UInt64(pinCount) else {
        diagnostics.append(
          "GPIO range \(raw.nodeName) is not offered: it is outside the controller's pins")
        continue
      }
      guard functionFits else {
        diagnostics.append(
          "GPIO range \(raw.nodeName) is not offered: its GPIO function does not fit the mask")
        continue
      }
      let range = GPIORange(
        name: raw.nodeName, pinBase: Int(raw.pinBase), pinCount: Int(raw.pinCount),
        gpioFunction: raw.gpioFunction)
      for offset in 0..<range.pinCount {
        let pin = range.pinBase + offset
        if gpioRangeByPin[pin] == nil { gpioRangeByPin[pin] = range }
      }
    }

    states.reserveCapacity(description.states.count)
    for raw in description.states {
      do throws(Refused) {
        let state = try compile(raw, all: all, configurable: description.configurable)
        if let handle = state.handle {
          guard byHandle[handle] == nil else { throw Refused("its phandle is another state's") }
          byHandle[handle] = states.count
        }
        states.append(state)
      } catch {
        diagnostics.append("state \(raw.name) is not offered: \(error.why)")
      }
    }
  }

  private struct Refused: Error {
    let why: String
    init(_ why: String) { self.why = why }
  }

  private func compile(
    _ raw: PinctrlSingleState, all: UInt32, configurable: Bool
  ) throws(Refused) -> State {
    guard !raw.entries.isEmpty else { throw Refused("it names no pin") }
    var settings: [Setting] = []
    settings.reserveCapacity(raw.entries.count)
    for entry in raw.entries {
      let offset = UInt64(entry.offset)
      guard offset % bytes == 0, offset + bytes <= backend.byteCount else {
        throw Refused("no register at offset \(entry.offset)")
      }
      let first = Int(offset / bytes) * perRegister
      if bitPerMux {
        guard var rest = entry.mask, rest != 0, rest & ~all == 0 else {
          throw Refused("an entry without the bits it sets")
        }
        for index in 0..<perRegister {
          let field = functionMask << UInt32(index * fieldBits)
          let part = rest & field
          guard part != 0 else { continue }
          guard part == field else { throw Refused("an entry sets part of a pin's field") }
          rest &= ~field
          settings.append(
            Setting(pin: first + index, register: offset, mask: field, value: entry.value & field))
        }
        guard rest == 0 else { throw Refused("an entry sets bits that select nothing") }
      } else {
        guard entry.mask == nil else { throw Refused("bits of a register that is one pin") }
        settings.append(
          Setting(
            pin: first, register: offset, mask: functionMask, value: entry.value & functionMask))
      }
    }
    var seen = Set<Int>()
    let pins = settings.map(\.pin).filter { seen.insert($0).inserted }.sorted()

    var encoding = Encoding()
    var configuration = PinConfiguration()
    // A controller that is not a `pinconf-single`, or that packs several
    // pins into a register, has no configuration to give.
    if configurable, !bitPerMux {
      func toggle(_ given: PinctrlSingleSwitch?, _ what: String) throws(Refused)
        -> (PinctrlSingleSwitch, Bool?)?
      {
        guard var value = given else { return nil }
        guard value.mask != 0, value.mask & ~all == 0 else { throw Refused("\(what) has no bits") }
        value.input &= value.mask
        value.enable &= value.mask
        value.disable &= value.mask
        guard value.enable != value.disable else {
          throw Refused("\(what) is the same on and off")
        }
        let asked: Bool? =
          value.input == value.enable ? true : value.input == value.disable ? false : nil
        return (value, asked)
      }
      func field(_ given: PinctrlSingleField?, _ what: String) throws(Refused)
        -> (UInt32, UInt32)?
      {
        guard let value = given else { return nil }
        guard value.mask != 0, value.mask & ~all == 0 else { throw Refused("\(what) has no bits") }
        return (value.mask, (value.value & value.mask) >> UInt32(value.mask.trailingZeroBitCount))
      }
      let up = try toggle(raw.pullUp, "bias-pullup")
      let down = try toggle(raw.pullDown, "bias-pulldown")
      let schmitt = try toggle(raw.inputSchmitt, "input-schmitt-enable")
      encoding.pullUp = up?.0
      encoding.pullDown = down?.0
      encoding.inputSchmitt = schmitt?.0
      // Off is asked for only when every resistor the state names is off.
      let off = { (toggle: (PinctrlSingleSwitch, Bool?)?) in toggle == nil || toggle?.1 == false }
      if up?.1 == true, down?.1 == true {
        throw Refused("it pulls both up and down")
      } else if up?.1 == true {
        configuration.bias = .pullUp
      } else if down?.1 == true {
        configuration.bias = .pullDown
      } else if up != nil || down != nil, off(up), off(down) {
        configuration.bias = PinBias.none
      }
      configuration.inputSchmitt = schmitt?.1
      if let (mask, value) = try field(raw.driveStrength, "drive-strength") {
        encoding.driveStrength = mask
        configuration.driveStrength = value
      }
      if let (mask, value) = try field(raw.slewRate, "slew-rate") {
        encoding.slewRate = mask
        configuration.slewRate = value
      }
      if let (mask, value) = try field(raw.lowPowerMode, "low-power-mode") {
        encoding.lowPowerMode = mask
        configuration.lowPowerMode = value
      }
    }
    return State(
      name: raw.name, handle: raw.phandle, settings: settings, pins: pins, encoding: encoding,
      configuration: configuration)
  }

  // MARK: Registers

  private func read(_ register: UInt64) throws(DriverError) -> UInt32 {
    UInt32(
      truncatingIfNeeded: try backend.load(offset: register, width: width, ordering: .ordered)
        .get())
  }
  private func write(_ register: UInt64, _ value: UInt32) throws(DriverError) {
    try backend.store(offset: register, width: width, value: UInt64(value), ordering: .ordered)
      .get()
  }

  /// The register and the bits of it that select `pin`'s function.
  private func field(_ pin: Int) throws(DriverError) -> (register: UInt64, mask: UInt32) {
    guard pin >= 0, pin < pinCount else { throw .invalidRequest("no pin \(pin)") }
    let register = UInt64(pin / perRegister) * bytes
    return (register, functionMask << UInt32(pin % perRegister * fieldBits))
  }

  private func index(_ state: Int) throws(DriverError) -> Int {
    guard state >= 0, state < states.count else { throw .invalidRequest("no state \(state)") }
    return state
  }

  // MARK: Configuration

  private static func configured(
    _ value: UInt32, _ change: PinConfiguration, _ encoding: Encoding
  ) throws(DriverError) -> UInt32 {
    var value = value
    func off(_ toggle: PinctrlSingleSwitch?) {
      if let toggle { value = value & ~toggle.mask | toggle.disable }
    }
    func number(_ wanted: UInt32?, _ mask: UInt32?, _ what: String) throws(DriverError) {
      guard let wanted else { return }
      guard let mask else { throw .unsupported("the pin has no \(what)") }
      let shift = UInt32(mask.trailingZeroBitCount)
      guard wanted <= mask >> shift else { throw .invalidRequest("\(what) \(wanted) is too large") }
      value = value & ~mask | wanted << shift & mask
    }
    switch change.bias {
    case nil: break
    case PinBias.none?:
      guard encoding.pullUp != nil || encoding.pullDown != nil else {
        throw .unsupported("the pin has no bias")
      }
      off(encoding.pullUp)
      off(encoding.pullDown)
    case .pullUp?:
      guard let up = encoding.pullUp else { throw .unsupported("the pin has no pull-up") }
      off(encoding.pullDown)
      value = value & ~up.mask | up.enable
    case .pullDown?:
      guard let down = encoding.pullDown else { throw .unsupported("the pin has no pull-down") }
      off(encoding.pullUp)
      value = value & ~down.mask | down.enable
    }
    if let schmitt = change.inputSchmitt {
      guard let toggle = encoding.inputSchmitt else {
        throw .unsupported("the pin has no input hysteresis")
      }
      value = value & ~toggle.mask | (schmitt ? toggle.enable : toggle.disable)
    }
    try number(change.driveStrength, encoding.driveStrength, "drive strength")
    try number(change.slewRate, encoding.slewRate, "slew rate")
    try number(change.lowPowerMode, encoding.lowPowerMode, "low-power mode")
    return value
  }

  private static func configuration(_ value: UInt32, _ encoding: Encoding) -> PinConfiguration {
    var out = PinConfiguration()
    func on(_ toggle: PinctrlSingleSwitch?) -> Bool? {
      toggle.map { value & $0.mask == $0.enable }
    }
    func number(_ mask: UInt32?) -> UInt32? {
      mask.map { (value & $0) >> UInt32($0.trailingZeroBitCount) }
    }
    switch (on(encoding.pullUp), on(encoding.pullDown)) {
    case (nil, nil): break
    case (true?, _): out.bias = .pullUp
    case (_, true?): out.bias = .pullDown
    default: out.bias = PinBias.none
    }
    out.inputSchmitt = on(encoding.inputSchmitt)
    out.driveStrength = number(encoding.driveStrength)
    out.slewRate = number(encoding.slewRate)
    out.lowPowerMode = number(encoding.lowPowerMode)
    return out
  }

  // MARK: The family

  func describe(pin: Int) throws(DriverError) -> PinDescription {
    let place = try field(pin)
    let offset = String(place.register, radix: 16)
    return PinDescription(
      name: bitPerMux ? "pin\(pin)@\(offset).\(pin % perRegister)" : "pin\(pin)@\(offset)")
  }

  func describe(state: Int) throws(DriverError) -> PinStateDescription {
    let state = states[try index(state)]
    return PinStateDescription(
      name: state.name, firmwareHandle: state.handle, pins: state.pins,
      configuration: state.configuration)
  }

  func state(handle: UInt32) throws(DriverError) -> Int {
    guard let found = byHandle[handle] else {
      throw .invalidRequest("no state with handle \(handle)")
    }
    return found
  }

  func holder(pin: Int) throws(DriverError) -> Int? {
    _ = try field(pin)
    guard let holder = holders[pin], holder != Self.gpioHolder else { return nil }
    return holder
  }

  /// Puts a pin nothing holds any more on the function for unused pins.
  private func park(_ setting: Setting) throws(DriverError) {
    guard let functionOff else { return }
    let selector = functionOff << UInt32(setting.mask.trailingZeroBitCount) & setting.mask
    try write(setting.register, try read(setting.register) & ~setting.mask | selector)
  }

  /// Muxes one pin to the GPIO function of the first firmware range that
  /// covers it. The pin is owned before the write is published internally
  /// only after the hardware write succeeds; every ownership refusal is
  /// made before the first register access.
  mutating func requestGPIO(pin: Int) throws(DriverError) {
    let place = try field(pin)
    guard let range = gpioRangeByPin[pin] else {
      counters.refusedGPIORequests += 1
      throw .invalidRequest("pin \(pin) is not in a GPIO range")
    }
    if let holder = holders[pin] {
      counters.refusedGPIORequests += 1
      if holder == Self.gpioHolder {
        throw .invalidRequest("pin \(pin) is already held for GPIO")
      }
      throw .invalidRequest("pin \(pin) is held by state \(holder)")
    }
    let gpio: UInt32
    if bitPerMux {
      gpio = range.gpioFunction << UInt32(place.mask.trailingZeroBitCount) & place.mask
    } else {
      gpio = range.gpioFunction & place.mask
    }
    try write(place.register, try read(place.register) & ~place.mask | gpio)
    holders[pin] = Self.gpioHolder
    counters.gpioRequests += 1
  }

  /// Releases a GPIO hold and applies the controller's unused-pin parking
  /// rule. The hold is kept when parking fails, because a failed MMIO write
  /// is not evidence that the pin stopped being GPIO.
  mutating func releaseGPIO(pin: Int) throws(DriverError) {
    let place = try field(pin)
    guard holders[pin] == Self.gpioHolder else {
      throw .invalidRequest("pin \(pin) is not held for GPIO")
    }
    try park(Setting(pin: pin, register: place.register, mask: place.mask, value: 0))
    holders[pin] = nil
    counters.gpioReleases += 1
  }

  mutating func select(state: Int, replacing: Int?) throws(DriverError) {
    let wanted = try index(state)
    // The singular family operation has always been idempotent when its one
    // state is already selected. Keep that meaning while the batched
    // operation validates that a caller's replacement evidence is complete.
    guard !states[wanted].selected else { return }
    try select(states: [state], replacing: replacing.map { [$0] } ?? [])
  }

  /// Selects a simultaneous set of states as one ownership transition.
  /// Conflicting ownership is decided for the union of their pins before any
  /// register is read or written. The target states themselves may not share
  /// a pin: the family has one owner per pin, so such firmware cannot be
  /// represented by composing two independent selections.
  mutating func select(states wantedList: [Int], replacing leavingList: [Int]) throws(DriverError) {
    var wanted: [Int] = []
    var wantedSet = Set<Int>()
    for state in wantedList {
      let index = try index(state)
      guard wantedSet.insert(index).inserted else {
        throw .invalidRequest("pin-control state \(index) is repeated")
      }
      wanted.append(index)
    }
    var leaving: [Int] = []
    var leavingSet = Set<Int>()
    for state in leavingList {
      let index = try index(state)
      guard leavingSet.insert(index).inserted else {
        throw .invalidRequest("pin-control state \(index) to replace is repeated")
      }
      leaving.append(index)
    }
    guard wantedSet != leavingSet else { return }
    for state in leaving where !states[state].selected {
      throw .invalidRequest("state \(state) to replace is not selected")
    }
    for state in wanted where states[state].selected && !leavingSet.contains(state) {
      throw .invalidRequest("state \(state) is selected outside the replacement set")
    }

    var targetByPin: [Int: Int] = [:]
    targetByPin.reserveCapacity(wanted.reduce(0) { $0 + states[$1].pins.count })
    for state in wanted {
      for pin in states[state].pins {
        guard targetByPin[pin] == nil else {
          throw .invalidRequest("two target pin-control states use pin \(pin)")
        }
        targetByPin[pin] = state
      }
    }
    for pin in targetByPin.keys {
      if let holder = holders[pin], !leavingSet.contains(holder) {
        counters.refusedSelections += 1
        if holder == Self.gpioHolder {
          throw .invalidRequest("pin \(pin) is held for GPIO")
        }
        throw .invalidRequest("pin \(pin) is held by state \(holder)")
      }
    }

    for state in wanted where !states[state].selected {
      let encoding = states[state].encoding
      let configuration = states[state].configuration
      for setting in states[state].settings {
        var value = try read(setting.register) & ~setting.mask | setting.value
        value = try Self.configured(value, configuration, encoding)
        try write(setting.register, value)
      }
    }
    for state in wanted where !states[state].selected {
      for pin in states[state].pins { holders[pin] = state }
      states[state].selected = true
      counters.selections += 1
    }
    for state in leaving where !wantedSet.contains(state) {
      // The pins only the old position had are let go. Pins a kept target
      // state also owns have already changed owner above and are not parked.
      states[state].selected = false
      counters.releases += 1
      for setting in states[state].settings where holders[setting.pin] == state {
        holders[setting.pin] = nil
        try park(setting)
      }
    }
  }

  mutating func release(state: Int) throws(DriverError) {
    let leaving = try index(state)
    guard states[leaving].selected else {
      throw .invalidRequest("state \(leaving) is not selected")
    }
    states[leaving].selected = false
    counters.releases += 1
    for setting in states[leaving].settings where holders[setting.pin] == leaving {
      holders[setting.pin] = nil
      try park(setting)
    }
  }

  func multiplexer(pin: Int) throws(DriverError) -> UInt32 {
    let place = try field(pin)
    return (try read(place.register) & place.mask) >> UInt32(place.mask.trailingZeroBitCount)
  }

  func configuration(pin: Int) throws(DriverError) -> PinConfiguration {
    let place = try field(pin)
    guard let holder = holders[pin], holder != Self.gpioHolder else { return PinConfiguration() }
    return Self.configuration(try read(place.register), states[holder].encoding)
  }

  func configure(pin: Int, _ change: PinConfiguration) throws(DriverError) {
    let place = try field(pin)
    guard !change.isEmpty else { return }
    // How a pin's configuration is written is something only a state's
    // node says, so a pin no state holds has none to change.
    guard let holder = holders[pin], holder != Self.gpioHolder else {
      throw .unsupported("pin \(pin) is held by no state that says how it is configured")
    }
    let value = try read(place.register)
    try write(place.register, try Self.configured(value, change, states[holder].encoding))
  }

  // MARK: Power

  /// Keeps every register, for a controller about to lose power: what
  /// firmware set up on pins no state holds is lost with it otherwise.
  mutating func save() throws(DriverError) {
    let count = pinCount / perRegister
    var kept: [UInt32] = []
    kept.reserveCapacity(count)
    for index in 0..<count { kept.append(try read(UInt64(index) * bytes)) }
    saved = kept
  }

  /// Writes back the registers that are not as they were kept.
  mutating func restore() throws(DriverError) {
    guard let kept = saved else { return }
    for (index, value) in kept.enumerated() {
      let register = UInt64(index) * bytes
      if try read(register) != value {
        try write(register, value)
        counters.restoredRegisters += 1
      }
    }
    saved = nil
  }

  var summary: String {
    "\(pinCount) pins, \(states.count) states, \(holders.count) pins held, "
      + "\(counters.selections) selections, \(counters.releases) releases, "
      + "\(counters.refusedSelections) refused, \(counters.gpioRequests) GPIO requests"
  }
}
