import Foundation
import Metal
import MosaicMetal
import TVMM
import TvGpuGuest

struct CheckError: Error { let message: String }
func require<T>(_ v: T?, _ message: String) throws -> T {
  guard let v else { throw CheckError(message: message) }
  return v
}
func check(_ yes: Bool, _ message: String) throws { if !yes { throw CheckError(message: message) } }

// Local, grant-scoped service for one offscreen target allocated by the
// test. No external surface, user-selected file, or global lookup exists.
final class Offscreen: PresentHost {
  let binding: PresentBinding, driver: MetalSurfaceDevice, image: any MTLTexture
  var pinned = false, allowRead = false, failIndeterminate = false, forceNotSubmitted = false
  var aliasSource = false, drainOK = true
  /// The trusted execution clock handed to the device, in the frame
  /// deadline's domain. The failure-recovery cases replace it with a
  /// scripted clock to control exactly what the pre-commit resample sees.
  var clock: () -> UInt64
  init(_ b: PresentBinding, _ driver: MetalSurfaceDevice, _ source: any MTLTexture) {
    binding = b
    self.driver = driver
    image = source
    clock = { DispatchTime.now().uptimeNanoseconds }
  }
  func monotonicNow() -> UInt64 { DispatchTime.now().uptimeNanoseconds }
  func resolve(_ b: PresentBinding, local: UInt64, surface: Bool) -> PresentResource? {
    guard b == binding, local == (surface ? 19 : 73) else { return nil }
    return PresentResource(
      binding: b, local: local, object: surface ? 1 : (aliasSource ? 1 : 2), width: 64, height: 48,
      bgra8: true, renderPresent: surface, readBlit: !surface)
  }
  func pin(target: PresentResource, source: PresentResource?) -> UInt64? {
    guard !pinned, target.object == 1, source == nil || source?.object == 2 else { return nil }
    pinned = true
    allowRead = source != nil
    return 1
  }
  func submit(_ command: MetalPresentCommand, lease: UInt64) -> PresentSubmission {
    guard pinned && lease == 1 else { return .notSubmitted }
    if failIndeterminate { return .indeterminate }
    if forceNotSubmitted { return .notSubmitted }
    let result = driver.submit(bytes: command.bytes, by: 5, executionClock: clock) {
      guard self.allowRead && $0 == 73 else { return nil }
      return MosaicMetalSourceGrant(image: 73, client: 5, context: 44, epoch: 7, texture: self.image)
    }
    switch result {
    case .accepted: return .accepted
    case .notSubmitted: return .notSubmitted
    case .indeterminate: return .indeterminate
    }
  }
  func unpin(_ lease: UInt64) {
    precondition(pinned && lease == 1)
    pinned = false
    allowRead = false
  }
  func stopAndDrain(_ b: PresentBinding) -> Bool { drainOK && b == binding }
}

// A wire command exactly as a guest presentation encoder emits one: TMS1
// version 1, little-endian epoch, serial, surface, source, deadline, color
// and dimensions, trailing zero word.
func wireCommand(
  epoch: UInt64, serial: UInt64, surface: UInt64, source: UInt64, deadline: UInt64,
  color: UInt32, width: UInt32 = 64, height: UInt32 = 48
) -> [UInt8] {
  var out = Array("TMS1".utf8)
  func le(_ value: UInt64, _ count: Int) {
    for index in 0..<count { out.append(UInt8(truncatingIfNeeded: value >> (8 * index))) }
  }
  le(1, 2)
  le(source == 0 ? 1 : 2, 2)
  le(epoch, 8); le(serial, 8); le(surface, 8); le(source, 8); le(deadline, 8)
  le(UInt64(color), 4); le(UInt64(width), 4); le(UInt64(height), 4); le(0, 4)
  return out
}

/// Whether bytes are exactly the bound frame's TMC1 completion. Pixel
/// evidence is meaningless when a failure receipt names another frame, so the
/// harness uses the guest transport owner's strict wire parser and compares
/// the whole identity rather than only a phase byte.
func completionMatches(
  _ bytes: [UInt8]?, epoch: UInt64, serial: UInt64, surface: UInt64, phase: PresentPhase
) -> Bool {
  let wanted: MosaicPhase
  switch phase {
  case .gpuCompleted: wanted = .rendered
  case .compositorReleased: wanted = .released
  case .failed: wanted = .failed
  }
  guard let receipt = bytes.flatMap({ MosaicReceipt(bytes: $0) }) else { return false }
  return receipt.epoch == epoch && receipt.serial == serial && receipt.surface == surface
    && receipt.phase == wanted
}

// Replace one little-endian field of a wire command. The offsets are the
// TMS1 format's; the tests use this only to make one defect at a time.
func replaceWireWord(_ bytes: inout [UInt8], at offset: Int, value: UInt64, count: Int) {
  for index in 0..<count { bytes[offset + index] = UInt8(truncatingIfNeeded: value >> (8 * index)) }
}

// Bounded failure recovery of the presentation channel, exercised end to end
// against the real Metal queue: stale completions, an out-of-order release,
// an indeterminate submission, an expired deadline, a GPU failure event and
// a drain timeout. A failed channel keeps its pins until a successful drain;
// a drain timeout never unpins.
func failureRecovery(queue: MTLCommandQueue, target: any MTLTexture, console: GuestConsole) throws {
  func channel() throws -> (Offscreen, MetalPresentation) {
    let grant = try require(
      MosaicGrant(
        client: 5, context: 44, compositor: 9, epoch: 7, surface: 19, width: 64, height: 48,
        chargedBytes: 12288),
      "grant")
    let device = try require(MetalSurfaceDevice(grant: grant, queue: queue, target: target), "driver")
    let binding = try require(PresentBinding(guest: 1, context: 44, epoch: 7), "binding")
    // No blit readback occurs in the failure scenarios; the target stands in
    // for the never-read source image.
    let host = Offscreen(binding, device, target)
    let vmm = try require(MetalPresentation(binding: binding, maxInFlight: 1, host: host), "channel")
    return (host, vmm)
  }

  // Stale or foreign completion events complete nothing and release nothing.
  do {
    let (host, vmm) = try channel()
    let now = host.monotonicNow()
    let wire = wireCommand(
      epoch: 7, serial: 1, surface: 19, source: 0, deadline: now + 5_000_000_000,
      color: 0xff80_4020)
    try check(vmm.receive(wire) == .submitted && host.pinned, "stale: submission")
    try check(
      vmm.completed(epoch: 8, serial: 1, surface: 19, phase: .gpuCompleted) == nil
        && vmm.completed(epoch: 7, serial: 2, surface: 19, phase: .gpuCompleted) == nil
        && vmm.completed(epoch: 7, serial: 1, surface: 20, phase: .compositorReleased) == nil,
      "stale completions must produce no completion bytes")
    try check(host.pinned, "stale completions must not release the frame")
    var event: MosaicReceipt?
    while host.monotonicNow() < now + 5_000_000_000 && event == nil {
      event = host.driver.poll()
      if event == nil { Thread.sleep(forTimeInterval: 0.001) }
    }
    let gpuEvent = try require(event, "stale: GPU completion timeout")
    let gpuDone = vmm.completed(
      epoch: gpuEvent.epoch, serial: gpuEvent.serial, surface: gpuEvent.surface,
      phase: .gpuCompleted)
    try check(
      completionMatches(
        gpuDone, epoch: gpuEvent.epoch, serial: gpuEvent.serial, surface: gpuEvent.surface,
        phase: .gpuCompleted) && host.pinned,
      "genuine GPU completion after stale events")
    let release = vmm.completed(
      epoch: gpuEvent.epoch, serial: gpuEvent.serial, surface: gpuEvent.surface,
      phase: .compositorReleased)
    try check(
      completionMatches(
        release, epoch: gpuEvent.epoch, serial: gpuEvent.serial, surface: gpuEvent.surface,
        phase: .compositorReleased) && !host.pinned,
      "genuine release after stale events")
    try check(vmm.close(), "stale: drain")
    console.note("Stale-completion recovery passed: foreign events released nothing, genuine sequence completed.")
  }

  // A compositor release ahead of the GPU completion fails the channel: the
  // failure completion is exact, the pin is retained, no further command or
  // completion moves, and only a drain releases the lease.
  do {
    let (host, vmm) = try channel()
    let now = host.monotonicNow()
    let wire = wireCommand(
      epoch: 7, serial: 1, surface: 19, source: 0, deadline: now + 5_000_000_000,
      color: 0xff80_4020)
    try check(vmm.receive(wire) == .submitted, "out-of-order: submission")
    let failure = vmm.completed(epoch: 7, serial: 1, surface: 19, phase: .compositorReleased)
    try check(
      completionMatches(failure, epoch: 7, serial: 1, surface: 19, phase: .failed),
      "out-of-order release must fail the channel")
    try check(host.pinned, "failed channel must keep its pin")
    let later = wireCommand(
      epoch: 7, serial: 2, surface: 19, source: 0, deadline: now + 5_000_000_000,
      color: 0xff80_4020)
    try check(vmm.receive(later) == .rejected, "failed channel must reject further commands")
    try check(
      vmm.completed(epoch: 7, serial: 1, surface: 19, phase: .gpuCompleted) == nil,
      "failed channel must ignore later events")
    try check(vmm.close() && !host.pinned, "drain releases the failed frame")
    console.note("Out-of-order release recovery passed: channel failed exactly once, pin retained until drain.")
  }

  // An indeterminate submission is a bounded failure, never a silent drop:
  // the failure completion is returned at submission time and the lease is
  // retained until the drain.
  do {
    let (host, vmm) = try channel()
    host.failIndeterminate = true
    let now = host.monotonicNow()
    let wire = wireCommand(
      epoch: 7, serial: 1, surface: 19, source: 0, deadline: now + 5_000_000_000,
      color: 0xff80_4020)
    guard case .failed(let bytes) = vmm.receive(wire) else {
      throw CheckError(message: "indeterminate submission must fail in band")
    }
    try check(
      completionMatches(bytes, epoch: 7, serial: 1, surface: 19, phase: .failed),
      "indeterminate completion identity")
    try check(host.pinned, "indeterminate submission must keep its pin")
    try check(vmm.receive(wire) == .rejected, "failed channel must reject replay")
    try check(vmm.close() && !host.pinned, "drain after indeterminate submission")
    console.note("Indeterminate submission recovery passed: in-band failure, pin retained until drain.")
  }

  // A command whose deadline has passed is refused before anything is
  // pinned, while the same command inside its deadline is accepted.
  do {
    let (host, vmm) = try channel()
    let now = host.monotonicNow()
    let expired = wireCommand(
      epoch: 7, serial: 1, surface: 19, source: 0, deadline: now, color: 0xff80_4020)
    try check(vmm.receive(expired) == .rejected && !host.pinned, "expired deadline must be refused before pinning")
    let live = wireCommand(
      epoch: 7, serial: 1, surface: 19, source: 0, deadline: now + 5_000_000_000,
      color: 0xff80_4020)
    try check(vmm.receive(live) == .submitted && host.pinned, "live deadline must be accepted")
    try check(vmm.close(), "deadline: drain")
    console.note("Deadline refusal passed: expired command pinned nothing, live command accepted.")
  }

  // Execution-deadline enforcement end to end: a command whose wire deadline
  // is live when the channel admits it can still reach the device after the
  // deadline has arrived. The trusted execution clock is sampled before
  // encoder creation and again immediately before commit; a clock that is
  // inside the deadline at the first sample and exactly at the deadline at
  // the pre-commit resample makes the submission a definite non-execution:
  // nothing is committed, no command stays in flight, the surface pixels are
  // untouched and the pin is released atomically with the refusal.
  do {
    let (host, vmm) = try channel()
    let now = host.monotonicNow()
    let deadline = now + 5_000_000_000
    var sample = 0
    host.clock = {
      sample += 1
      return sample == 1 ? now : deadline
    }
    let wire = wireCommand(
      epoch: 7, serial: 1, surface: 19, source: 0, deadline: deadline, color: 0xff80_4020)
    let region = MTLRegionMake2D(0, 0, 64, 48)
    var before = [UInt8](repeating: 0, count: 12_288)
    before.withUnsafeMutableBytes {
      target.getBytes($0.baseAddress!, bytesPerRow: 256, from: region, mipmapLevel: 0)
    }
    try check(
      vmm.receive(wire) == .rejected && !host.pinned,
      "execution at the deadline must not be admitted")
    try check(sample >= 2, "the execution clock must be resampled before commit")
    try check(host.driver.poll() == nil, "refused execution must leave no command in flight")
    var after = [UInt8](repeating: 1, count: 12_288)
    after.withUnsafeMutableBytes {
      target.getBytes($0.baseAddress!, bytesPerRow: 256, from: region, mipmapLevel: 0)
    }
    try check(after == before, "refused execution must not touch the surface")
    try check(vmm.close(), "execution-deadline: drain")
    console.note(
      "Execution-deadline enforcement passed: pre-commit resample at the deadline committed nothing, surface untouched.")
  }

  // A trusted GPU failure event fails the channel once, in order, with the
  // pin retained until the drain.
  do {
    let (host, vmm) = try channel()
    let now = host.monotonicNow()
    let wire = wireCommand(
      epoch: 7, serial: 1, surface: 19, source: 0, deadline: now + 5_000_000_000,
      color: 0xff80_4020)
    try check(vmm.receive(wire) == .submitted, "failure-event: submission")
    let failure = vmm.completed(epoch: 7, serial: 1, surface: 19, phase: .failed)
    try check(
      completionMatches(failure, epoch: 7, serial: 1, surface: 19, phase: .failed),
      "GPU failure event must fail the channel")
    try check(host.pinned, "failure event must keep its pin")
    try check(vmm.close() && !host.pinned, "drain after failure event")
    console.note("GPU failure recovery passed: failure completion exact, pin retained until drain.")
  }

  // A drain timeout never unpins: close reports the timeout, keeps every
  // lease, and only the later successful drain releases them.
  do {
    let (host, vmm) = try channel()
    host.drainOK = false
    let now = host.monotonicNow()
    let wire = wireCommand(
      epoch: 7, serial: 1, surface: 19, source: 0, deadline: now + 5_000_000_000,
      color: 0xff80_4020)
    try check(vmm.receive(wire) == .submitted, "drain-timeout: submission")
    try check(!vmm.close(), "drain timeout must report failure")
    try check(host.pinned, "drain timeout must never unpin")
    host.drainOK = true
    try check(vmm.close() && !host.pinned, "successful drain releases the lease")
    console.note("Drain-timeout recovery passed: timeout unpinned nothing, later drain released exactly once.")
  }

  // Malformed wire input is rejected before resolution or pinning. Each case
  // differs from one sound command in exactly one field, so acceptance would
  // name the validation hole rather than ambient malformed input.
  do {
    let (host, vmm) = try channel()
    let now = host.monotonicNow()
    let good = wireCommand(
      epoch: 7, serial: 1, surface: 19, source: 0, deadline: now + 5_000_000_000,
      color: 0xff80_4020)
    func defected(at offset: Int, value: UInt64, count: Int) -> [UInt8] {
      var bytes = good
      replaceWireWord(&bytes, at: offset, value: value, count: count)
      return bytes
    }
    var badMagic = good
    badMagic[0] ^= 1
    var malformed: [(String, [UInt8])] = [
      ("short", Array(good.dropLast())),
      ("bad-magic", badMagic),
      ("bad-version", defected(at: 4, value: 2, count: 2)),
      ("bad-operation", defected(at: 6, value: 3, count: 2)),
      ("zero-epoch", defected(at: 8, value: 0, count: 8)),
      ("zero-serial", defected(at: 16, value: 0, count: 8)),
      ("zero-surface", defected(at: 24, value: 0, count: 8)),
      ("zero-deadline", defected(at: 40, value: 0, count: 8)),
      ("clear-with-source", defected(at: 32, value: 73, count: 8)),
      ("zero-width", defected(at: 52, value: 0, count: 4)),
      ("oversize-width", defected(at: 52, value: 16_385, count: 4)),
      ("zero-height", defected(at: 56, value: 0, count: 4)),
      ("oversize-height", defected(at: 56, value: 16_385, count: 4)),
      ("trailing-nonzero", defected(at: 60, value: 1, count: 4)),
    ]
    var blitColor = wireCommand(
      epoch: 7, serial: 1, surface: 19, source: 73, deadline: now + 5_000_000_000,
      color: 0)
    replaceWireWord(&blitColor, at: 48, value: 1, count: 4)
    malformed.append(("blit-with-color", blitColor))
    for (name, bytes) in malformed {
      try check(vmm.receive(bytes) == .rejected && !host.pinned, "malformed wire must be rejected: " + name)
    }
    console.note("Malformed-wire rejection passed: every one-field defect pinned nothing.")
  }

  // Syntactically sound commands still carry no authority outside the bound
  // epoch, resources, dimensions and object separation. A refusal happens
  // before a lease exists.
  do {
    let (host, vmm) = try channel()
    let now = host.monotonicNow()
    let good = wireCommand(
      epoch: 7, serial: 1, surface: 19, source: 0, deadline: now + 5_000_000_000,
      color: 0xff80_4020)
    var wrongEpoch = good
    replaceWireWord(&wrongEpoch, at: 8, value: 8, count: 8)
    var wrongSurface = good
    replaceWireWord(&wrongSurface, at: 24, value: 20, count: 8)
    var wrongWidth = good
    replaceWireWord(&wrongWidth, at: 52, value: 32, count: 4)
    var wrongHeight = good
    replaceWireWord(&wrongHeight, at: 56, value: 32, count: 4)
    let wrongSource = wireCommand(
      epoch: 7, serial: 1, surface: 19, source: 74, deadline: now + 5_000_000_000,
      color: 0)
    for (name, bytes) in [
      ("wrong-epoch", wrongEpoch), ("unknown-surface", wrongSurface),
      ("width-mismatch", wrongWidth), ("height-mismatch", wrongHeight),
      ("unknown-source", wrongSource),
    ] {
      try check(vmm.receive(bytes) == .rejected && !host.pinned, "resource authority refusal: " + name)
    }
    host.aliasSource = true
    let aliasing = wireCommand(
      epoch: 7, serial: 1, surface: 19, source: 73, deadline: now + 5_000_000_000,
      color: 0)
    try check(vmm.receive(aliasing) == .rejected && !host.pinned, "source and target objects must differ")
    console.note("Resource-authority rejection passed: wrong binding, object, dimensions and aliasing pinned nothing.")
  }

  // A submission that never reaches the device releases its pin exactly once:
  // rejection is atomic, with no lease left behind for a later drain.
  do {
    let (host, vmm) = try channel()
    host.forceNotSubmitted = true
    let now = host.monotonicNow()
    let wire = wireCommand(
      epoch: 7, serial: 1, surface: 19, source: 0, deadline: now + 5_000_000_000,
      color: 0xff80_4020)
    try check(vmm.receive(wire) == .rejected && !host.pinned, "unsubmitted command must release its pin")
    try check(vmm.close(), "unsubmitted channel drains empty")
    console.note("Unsubmitted-command atomicity passed: no lease survived the refused submission.")
  }
}

func run(guest: Bool) throws {
  let gpu = try require(MTLCreateSystemDefaultDevice(), "Metal device unavailable")
  let queue = try require(gpu.makeCommandQueue(), "Metal queue unavailable")
  let desc = MTLTextureDescriptor.texture2DDescriptor(
    pixelFormat: .bgra8Unorm, width: 64, height: 48, mipmapped: false)
  desc.usage = [.shaderRead, .renderTarget]
  desc.storageMode = .shared
  let target = try require(gpu.makeTexture(descriptor: desc), "target")
  let backbuffer = try require(gpu.makeTexture(descriptor: desc), "offscreen compositor output")
  let source = try require(gpu.makeTexture(descriptor: desc), "source")
  let region = MTLRegionMake2D(0, 0, 64, 48)
  let pattern = (0..<12288).map { UInt8(truncatingIfNeeded: $0 * 37) }
  pattern.withUnsafeBytes {
    source.replace(region: region, mipmapLevel: 0, withBytes: $0.baseAddress!, bytesPerRow: 256)
  }
  let grant = try require(
    MosaicGrant(
      client: 5, context: 44, compositor: 9, epoch: 7, surface: 19, width: 64, height: 48,
      chargedBytes: 12288),
    "grant")
  let device = try require(MetalSurfaceDevice(grant: grant, queue: queue, target: target), "driver")
  let binding = try require(PresentBinding(guest: 1, context: 44, epoch: 7), "binding")
  let host = Offscreen(binding, device, source)
  let vmm = try require(MetalPresentation(binding: binding, maxInFlight: 1, host: host), "channel")
  let console = GuestConsole()
  var lane = MetalPresentationLane(grant)
  var guestDeadline: UInt64 = 0
  if guest {
    try console.begin()
    let now = host.monotonicNow()
    guestDeadline = now + 10_000_000_000
    try console.reply(console.word(now) + console.word(guestDeadline))
  }
  for op in [MetalSurfaceOp.clear(0xff80_4020), .blit(73)] {
    let now = host.monotonicNow()
    let serial: UInt64
    let deadline: UInt64
    let wire: [UInt8]
    if guest {
      wire = try console.request()
      let c = try require(MetalSurfaceCommand(bytes: wire, grant: grant), "guest command")
      serial = c.serial
      deadline = c.deadline
      try check(
        c.operation == op && c.deadline == guestDeadline
          && c.serial == (op == .clear(0xff80_4020) ? 1 : 2), "unexpected guest request")
      try check(vmm.receive(wire) == .submitted, "TVMM refused guest submission")
    } else {
      let command = try require(
        lane.present(
          by: 5, epoch: 7, now: now, deadline: now + 5_000_000_000,
          operation: op, canRead: { $0 == 73 }
        ) { wire in
          switch vmm.receive(wire) {
          case .submitted: return .accepted
          case .rejected: return .notSubmitted
          case .failed: return .indeterminate
          }
        }, "TVMM→Metal submission")
      serial = command.serial
      deadline = command.deadline
      wire = command.bytes
    }
    try check(
      host.pinned && (guest || !lane.reusable)
        && device.release(by: 9, epoch: 7, serial: serial) == nil, "early release")
    var event: MosaicReceipt?
    while host.monotonicNow() < deadline && event == nil {
      event = device.poll()
      if event == nil { Thread.sleep(forTimeInterval: 0.001) }
    }
    let gpuEvent = try require(event, "GPU completion timeout")
    try check(gpuEvent.phase == .rendered, "GPU error")
    func forward(_ e: MosaicReceipt, _ p: PresentPhase) -> [UInt8]? {
      vmm.completed(epoch: e.epoch, serial: e.serial, surface: e.surface, phase: p)
    }
    let done = try require(forward(gpuEvent, .gpuCompleted), "TVMM GPU completion")
    try check(
      completionMatches(
        done, epoch: gpuEvent.epoch, serial: gpuEvent.serial, surface: gpuEvent.surface,
        phase: .gpuCompleted) && done == gpuEvent.bytes
        && (guest || (lane.complete(done) && !lane.reusable)) && host.pinned,
      "render receipt")
    var pixels = [UInt8](repeating: 0, count: pattern.count)
    pixels.withUnsafeMutableBytes {
      target.getBytes($0.baseAddress!, bytesPerRow: 256, from: region, mipmapLevel: 0)
    }
    let clear = op == .clear(0xff80_4020)
    let expected = clear ? (0..<pattern.count).map { [UInt8(32), 64, 128, 255][$0 % 4] } : pattern
    try check(pixels == expected, "GPU readback mismatch")
    if guest {
      try console.reply(done)
      try console.rendered()
    }
    let frame = try require(MetalSurfaceCommand(bytes: wire, grant: grant), "composition frame")
    let scene = try require(
      MosaicComposition.begin(
        by: grant.compositor, backbuffer: backbuffer, queue: queue,
        layers: [MosaicLayer(device: device, frame: frame, x: 0, y: 0)]), "composition")
    try check(
      device.release(by: grant.compositor, epoch: frame.epoch, serial: serial) == nil && host.pinned,
      "source must stay pinned until the compositor copy completes")
    var receipts: [MosaicReceipt]?
    while host.monotonicNow() < deadline && receipts == nil {
      receipts = scene.collect()
      if receipts == nil { Thread.sleep(forTimeInterval: 0.001) }
    }
    let ack = try require(receipts?.first, "compositor copy timeout")
    try check(receipts?.count == 1 && ack.phase == .released && scene.collect() == nil,
      "release must come once from the completed composition")
    var composed = [UInt8](repeating: 0, count: expected.count)
    composed.withUnsafeMutableBytes {
      backbuffer.getBytes($0.baseAddress!, bytesPerRow: 256, from: region, mipmapLevel: 0)
    }
    try check(composed == expected, "compositor output mismatch")
    let release = try require(forward(ack, .compositorReleased), "TVMM compositor completion")
    try check(
      completionMatches(
        release, epoch: ack.epoch, serial: ack.serial, surface: ack.surface,
        phase: .compositorReleased) && release == ack.bytes
        && (guest || (lane.complete(release) && lane.reusable)) && !host.pinned,
      "release receipt")
    try check(vmm.receive(wire) == .rejected, "replay")
    if guest { try console.reply(release) }
    console.note(
      "\(clear ? "Clear" : "Blit") passed: \(pixels.count/4) pixels match on the guest surface and compositor output; GPU and compositor copy receipts match."
    )
  }
  try check(vmm.close(), "drain")
  if !guest {
    // The booted guest drives only the happy path through the relay; the
    // bounded failure-recovery cases exercise the same channel and driver
    // against the real queue here.
    try failureRecovery(queue: queue, target: target, console: console)
  }
  if guest { try console.finish() }
  console.note(
    "Device: \(gpu.name). \(guest ? "QEMU debug guest and monitor relay" : "Hosted, no booted guest"); no physical scanout or W4/W11 acceptance."
  )
}

do { try run(guest: CommandLine.arguments.dropFirst().elementsEqual(["--guest-stdio"])) } catch {
  FileHandle.standardError.write(Data("NOT VERIFIED: \(error)\n".utf8))
  exit(1)
}
