import TarwinPower

/// The kernel's path to the DeviceKit manager during a transition. The
/// composition implements it once over the manager's `DeviceRoot`.
public protocol DeviceManagerLink: ~Copyable {
  /// The Boot clock.
  mutating func bootNow() -> UInt64
  /// Queue a request for the manager. False means nothing was sent: no
  /// manager is reading, or its queue has no room.
  mutating func post(_ request: DeviceSleepRequest) -> Bool
  /// Block the transition's thread until the manager's next answer, or
  /// until `deadline` on the Boot clock, and then return nil.
  mutating func nextReply(until deadline: UInt64) -> DeviceSleepReply?
  /// A request's deadline passed without its answer. The manager's
  /// supervisor treats the device's driver as hung (DeviceKit.md section 8).
  mutating func unanswered(_ request: DeviceSleepRequest)
}

/// How long the kernel waits for devices, in Boot-time nanoseconds, supplied
/// by the board. `suspend` bounds all devices' suspension together;
/// `resume` bounds one wait for one device's resume.
public struct DeviceSleepBudget: Equatable, Sendable {
  public let suspend: UInt64
  public let resume: UInt64
  public init?(suspend: UInt64, resume: UInt64) {
    guard suspend != 0, resume != 0 else { return nil }
    self.suspend = suspend
    self.resume = resume
  }
}

/// How long the device phases of transitions took (DeviceKit.md section
/// 16.3 bounds each on reference devices).
public struct DeviceSleepTimes: Equatable, Sendable {
  /// From the first suspend request to the last device's answer, for the
  /// most recent transition, and the longest over all of them.
  public internal(set) var lastSuspend: UInt64 = 0
  public internal(set) var worstSuspend: UInt64 = 0
  /// From the first resume request to the last device running again.
  public internal(set) var lastResume: UInt64 = 0
  public internal(set) var worstResume: UInt64 = 0
}

/// Asks the DeviceKit manager to suspend and resume the devices of the
/// power plane, one node at a time in the order `SystemSleep` or
/// `SystemShutdown` walks them, and waits for each answer. A board's
/// `SuspendPlatform` forwards `suspendDevice` and `resumeDevice` here.
public struct DeviceSleepDriver: ~Copyable {
  public private(set) var requests: DeviceSleepRequests
  public let budget: DeviceSleepBudget
  public private(set) var times = DeviceSleepTimes()
  private var suspendStart: UInt64 = 0
  private var resumeStart: UInt64 = 0
  private var resuming = false

  public init(requests: consuming DeviceSleepRequests, budget: DeviceSleepBudget) {
    self.requests = requests
    self.budget = budget
  }

  private mutating func answer<Link: DeviceManagerLink & ~Copyable>(
    node: Int, deadline: UInt64, link: inout Link
  ) -> DeviceSleepStatus? {
    while let reply = link.nextReply(until: deadline) {
      if let status = requests.settle(node: node, reply) { return status }
      // An answer to something else; it does not extend the wait.
      if link.bootNow() >= deadline { break }
    }
    return nil
  }

  /// Ask the manager to suspend one device. True only when it answered that
  /// the device is suspended. False leaves the device running, except when
  /// the request was not answered in time and its withdrawal did not bring
  /// the device back: then the device is lost and is not asked again until
  /// the manager reinstates it.
  public mutating func suspend<Link: DeviceManagerLink & ~Copyable>(
    node: Int, reason: DeviceSleepReason, link: inout Link
  ) -> Bool {
    let now = link.bootNow()
    if requests.down == requests.lost {
      suspendStart = now
      resuming = false
    }
    let (end, overflow) = suspendStart.addingReportingOverflow(budget.suspend)
    let deadline = overflow ? UInt64.max : end
    guard !resuming, now < deadline,
      let request = requests.ask(node: node, kind: .suspend, reason: reason, deadline: deadline)
    else { return false }
    guard link.post(request) else {
      _ = requests.unsend(node: node, request)
      return false
    }
    if let status = answer(node: node, deadline: deadline, link: &link) {
      guard status == .done else { return false }
      let took = link.bootNow() &- suspendStart
      times.lastSuspend = took
      if took > times.worstSuspend { times.worstSuspend = took }
      return true
    }
    // No answer in time. The device may be suspending or suspended, so the
    // request is withdrawn by asking for running, under a fresh bound.
    link.unanswered(request)
    let from = link.bootNow()
    let (withdrawEnd, withdrawOverflow) = from.addingReportingOverflow(budget.resume)
    let withdrawDeadline = withdrawOverflow ? UInt64.max : withdrawEnd
    guard
      let withdraw = requests.ask(
        node: node, kind: .resume, reason: reason, deadline: withdrawDeadline)
    else {
      _ = requests.abandon(node: node)
      return false
    }
    guard link.post(withdraw) else {
      _ = requests.abandon(node: node)
      return false
    }
    switch answer(node: node, deadline: withdrawDeadline, link: &link) {
    case .done:
      break
    case .refused:
      // The device stays where it is, and nothing said where that is.
      _ = requests.abandon(node: node)
    case nil:
      _ = requests.abandon(node: node)
      link.unanswered(withdraw)
    }
    return false
  }

  /// Ask the manager to resume one device. True when it answered that the
  /// device is running. False means not yet: the transition's recovery calls
  /// again, which waits on the same request while it is unanswered and asks
  /// afresh after a refusal.
  public mutating func resume<Link: DeviceManagerLink & ~Copyable>(
    node: Int, reason: DeviceSleepReason, link: inout Link
  ) -> Bool {
    let now = link.bootNow()
    if !resuming {
      resuming = true
      resumeStart = now
    }
    let (end, overflow) = now.addingReportingOverflow(budget.resume)
    let deadline = overflow ? UInt64.max : end
    var posted: DeviceSleepRequest?
    if requests.state(of: node) != .resuming {
      guard
        let request = requests.ask(node: node, kind: .resume, reason: reason, deadline: deadline)
      else { return false }
      guard link.post(request) else {
        _ = requests.unsend(node: node, request)
        return false
      }
      posted = request
    }
    guard let status = answer(node: node, deadline: deadline, link: &link) else {
      if let posted { link.unanswered(posted) }
      return false
    }
    guard status == .done else { return false }
    let took = link.bootNow() &- resumeStart
    times.lastResume = took
    if requests.down == requests.lost {
      resuming = false
      if took > times.worstResume { times.worstResume = took }
    }
    return true
  }

  /// The manager reports a lost device running again.
  public mutating func reinstate(node: Int) -> Bool { requests.reinstate(node: node) }
}
