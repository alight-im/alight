import AppKit
import Foundation
import IOKit.ps
import HostedDeviceWire
import MacPowerWire

/// Observation and publication are serialized on the main run loop.
public final class MacPowerHost: @unchecked Sendable {
  private let channel: any HostedDeviceChannel
  private let center: NotificationCenter
  private let workspaceCenter: NotificationCenter
  private let sampleSources: () -> [PowerSourceSample]
  private let sampleEnvironment: () -> (UInt32, Bool)
  private let makeSystemPower: @MainActor () -> MacSystemPowerController?
  /// Process power assertions held for the hosted machine's central policy.
  /// Use `setActive` on this object rather than taking a second assertion in
  /// another component; arbitration between independent Tarwin policies belongs
  /// to the host composition above this serialized power owner.
  public internal(set) var assertions = MacPowerAssertionController()
  private var tokens: [(NotificationCenter, NSObjectProtocol)] = []
  private var source: CFRunLoopSource?
  private var systemPower: MacSystemPowerController?
  private var sequence: UInt64 = 0
  /// Answer false while the hosted machine cannot tolerate host idle sleep.
  /// The default nil answer preserves normal macOS power policy. Set this on
  /// the main actor before traffic starts; it is evaluated synchronously when
  /// the root power domain asks whether idle sleep may proceed.
  public var permitsIdleSleep: (@MainActor () -> Bool)?
  @MainActor public init(channel: any HostedDeviceChannel, center: NotificationCenter = .default,
    workspaceCenter: NotificationCenter? = nil, sources: (() -> [PowerSourceSample])? = nil,
    environment: (() -> (UInt32, Bool))? = nil,
    systemPower makeSystemPower: (@MainActor () -> MacSystemPowerController?)? = nil,
    observe: Bool = true) {
    self.channel = channel; self.center = center
    self.workspaceCenter = workspaceCenter ?? NSWorkspace.shared.notificationCenter
    sampleSources = sources ?? Self.readSources
    sampleEnvironment = environment ?? {
      (Self.thermalRawValue(ProcessInfo.processInfo.thermalState), ProcessInfo.processInfo.isLowPowerModeEnabled)
    }
    self.makeSystemPower = makeSystemPower ?? { MacSystemPowerController() }
    if observe { start() }
  }
  deinit { cleanup() }
  private func cleanup() {
    for (center, token) in tokens { center.removeObserver(token) }; tokens.removeAll()
    assertions.stop()
    if let source { CFRunLoopSourceInvalidate(source); self.source = nil }
    systemPower?.stop()
    systemPower = nil
  }
  @MainActor public func start() {
    guard tokens.isEmpty else { return }
    for name in [ProcessInfo.thermalStateDidChangeNotification, Notification.Name.NSProcessInfoPowerStateDidChange] {
      let token = center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
        MainActor.assumeIsolated { self?.refresh() }
      }
      tokens.append((center,token))
    }
    if systemPower == nil {
      systemPower = self.makeSystemPower()
      systemPower?.onEvent = { [weak self] event in
        self?.sendSystemEvent(event)
        if event == .wake { self?.refresh() }
      }
      systemPower?.permitsIdleSleep = { [weak self] in
        self?.permitsIdleSleep?() ?? true
      }
    }
    if systemPower == nil {
      for (name, event) in [(NSWorkspace.willSleepNotification,PowerSystemEvent.sleep), (NSWorkspace.didWakeNotification,.wake)] {
        let token = workspaceCenter.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
          MainActor.assumeIsolated {
            self?.sendSystemEvent(event)
            if event == .wake { self?.refresh() }
          }
        }
        tokens.append((workspaceCenter,token))
      }
    }
    if let source = IOPSNotificationCreateRunLoopSource({ context in
      guard let context else { return }
      let owner = Unmanaged<MacPowerHost>.fromOpaque(context).takeUnretainedValue()
      MainActor.assumeIsolated { owner.refresh() }
    }, Unmanaged.passUnretained(self).toOpaque())?.takeRetainedValue() {
      self.source = source
      CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
    }
    refresh()
  }
  @MainActor public func stop() { cleanup() }
  public static func thermalRawValue(_ value: ProcessInfo.ThermalState) -> UInt32 {
    switch value { case .nominal: 0; case .fair: 1; case .serious: 2; case .critical: 3; @unknown default: 3 }
  }
  public static func normalizedSources(_ sources: [PowerSourceSample]) -> [PowerSourceSample] {
    let present = sources.filter { $0.isPresent }
    return present.isEmpty ? [.mains] : Array(present.prefix(32))
  }
  public static func nanoseconds(minutes: Int) -> UInt64 {
    guard minutes > 0, UInt64(minutes) <= UInt64.max / 60_000_000_000 else { return 0 }
    return UInt64(minutes) * 60_000_000_000
  }
  static func sourceSample(id: UInt32, description: [String: Any]) -> PowerSourceSample? {
    guard let type = description[kIOPSTypeKey] as? String else { return nil }
    let kind: PowerSourceKind
    switch type {
    case kIOPSInternalBatteryType: kind = .battery
    case kIOPSUPSType: kind = .ups
    default: return nil
    }
    let present = description[kIOPSIsPresentKey] as? Bool ?? true
    let state = description[kIOPSPowerSourceStateKey] as? String
    let online = state == kIOPSACPowerValue
    let discharging = state == kIOPSBatteryPowerValue
    let charging = description[kIOPSIsChargingKey] as? Bool ?? false
    let current = (description[kIOPSCurrentCapacityKey] as? NSNumber)?.doubleValue ?? -1
    let maximum = (description[kIOPSMaxCapacityKey] as? NSNumber)?.doubleValue ?? 0
    let percent: UInt32 = current.isFinite && maximum.isFinite && current >= 0 && maximum > 0
      ? UInt32(max(0,min(100,(current / maximum * 100).rounded()))) : .max
    let timeToEmptyMinutes = (description[kIOPSTimeToEmptyKey] as? NSNumber)?.intValue ?? 0
    let timeToFullMinutes = (description[kIOPSTimeToFullChargeKey] as? NSNumber)?.intValue ?? 0
    let milliamps = (description["Current"] as? NSNumber)?.int64Value
      ?? (description["Amperage"] as? NSNumber)?.int64Value
    let millivolts = (description["Voltage"] as? NSNumber)?.int64Value
    return PowerSourceSample(
      id: id, kind: kind, percent: percent, isPresent: present,
      online: online, charging: charging,
      full: description[kIOPSIsChargedKey] as? Bool ?? false,
      timeToEmpty: discharging && !charging ? nanoseconds(minutes: timeToEmptyMinutes) : 0,
      timeToFull: charging ? nanoseconds(minutes: timeToFullMinutes) : 0,
      drawMilliwatts: milliwatts(currentMilliamps: milliamps, voltageMillivolts: millivolts))
  }
  /// Magnitude of instantaneous power in milliwatts from signed milliamps and
  /// millivolts; zero when either measurement is absent or invalid. mA × mV is
  /// microwatts; overflow or power beyond UInt32.max milliwatts clamps.
  public static func milliwatts(currentMilliamps: Int64?, voltageMillivolts: Int64?) -> UInt32 {
    guard let currentMilliamps, let voltageMillivolts, voltageMillivolts > 0,
      currentMilliamps != 0, currentMilliamps != Int64.min
    else { return 0 }
    let magnitude = currentMilliamps < 0 ? -currentMilliamps : currentMilliamps
    let product = magnitude.multipliedReportingOverflow(by: voltageMillivolts)
    let milliwatts = (product.overflow ? Int64.max : product.partialValue) / 1000
    return milliwatts >= Int64(UInt32.max) ? .max : UInt32(milliwatts)
  }
  public static func readSources() -> [PowerSourceSample] {
    guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
      let list = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef] else { return [.mains] }
    var samples: [PowerSourceSample] = []
    for (index, item) in list.enumerated() {
      guard let description = IOPSGetPowerSourceDescription(info,item)?.takeUnretainedValue() as? [String:Any],
        let sample = sourceSample(id: UInt32(index), description: description)
      else { continue }
      samples.append(sample)
    }
    return normalizedSources(samples)
  }
  @MainActor public func refresh() {
    let samples = Self.normalizedSources(sampleSources())
    withUnsafeTemporaryAllocation(of: UInt8.self, capacity: PowerWire.maximumPayload) { storage in
      let record = PowerSourceSample.recordSize
      let p = UnsafeMutableRawBufferPointer(
        rebasing: UnsafeMutableRawBufferPointer(storage)[..<(4 + record*samples.count)])
      Wire.write(UInt64(samples.count), to: p, at: 0, width: 4)
      for (index,sample) in samples.enumerated() {
        sample.encode(into: UnsafeMutableRawBufferPointer(
          rebasing: p[(4+record*index)..<(4+record*(index+1))]))
      }
      sequence &+= 1
      PowerWire.send(channel, kind: PowerKind.sources, sequence: sequence, payload: UnsafeRawBufferPointer(p))
    }
    let (thermal, lowPower) = sampleEnvironment()
    withUnsafeTemporaryAllocation(of: UInt8.self, capacity: 8) { storage in
      let p = UnsafeMutableRawBufferPointer(storage)
      Wire.write(UInt64(thermal), to: p, at: 0, width: 4)
      Wire.write(lowPower ? 1 : 0, to: p, at: 4, width: 4)
      sequence &+= 1
      PowerWire.send(channel, kind: PowerKind.environment, sequence: sequence, payload: UnsafeRawBufferPointer(p))
    }
  }
  @MainActor public func sendSystemEvent(_ event: PowerSystemEvent) {
    sequence &+= 1
    PowerWire.send(channel, kind: event.kind,
      sequence: sequence, payload: .init(start: nil, count: 0))
  }
}
