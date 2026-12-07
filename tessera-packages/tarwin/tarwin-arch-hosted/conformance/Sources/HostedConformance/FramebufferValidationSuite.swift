import TarwinArchHostedBoot
import TarwinArchHostedMachine
import TarwinBoot

// Supplemental hosted boot-console evidence. Sections 4.2 and 6.6 give a
// debug image one firmware framebuffer console, but section 34.1 has no
// catalog row for that boundary. This case therefore keeps the `hosted.`
// prefix while running tarwin-boot's production admission and renderer over
// the machine's real aperture rather than a bitmap owned by the test.

private struct HostedFramebufferHandoff {
  var block: [UInt8]
  var map: [UInt8]
  var blockAddress: UInt64
  var mapAddress: UInt64
}

private func framebufferHandoff(
  width: UInt32, height: UInt32, stride: UInt32, format: HostedPixelFormat,
  physicalBase: UInt64, security: UInt8
) -> HostedFramebufferHandoff {
  let regions = [
    PhysicalRegion(base: 0x10000, length: 0x1000, kind: 8, attributes: 0),
    PhysicalRegion(base: 0x12000, length: 0x1000, kind: 8, attributes: 0),
    PhysicalRegion(base: 0x20000, length: 0x1000, kind: 7, attributes: 0),
    PhysicalRegion(base: 0x40000, length: 0x1000, kind: 1, attributes: 0),
    PhysicalRegion(base: 0x50000, length: 0x1000, kind: 1, attributes: 0),
  ]
  var info = emptyBootInfo()
  info.year = 26
  info.month = 11
  info.week = 1
  info.mapAddress = 0x12000
  info.mapCount = UInt64(regions.count)
  info.deviceTree = 0x50000
  info.framebuffer = physicalBase
  info.width = width
  info.height = height
  info.stride = stride
  info.format = format.rawValue
  info.bootSet = 0x20000
  info.bootSetSize = 0x800
  info.kernelVirtual = 0xffff_8000_0000_4000
  info.kernelPhysical = 0x40000
  info.slot = 1
  info.security = security
  info.entropy0 = 0x9e37_79b9_7f4a_7c15
  var map: [UInt8] = []
  for region in regions {
    for offset in 0..<32 { map.append(regionByte(region, offset: UInt64(offset))) }
  }
  return HostedFramebufferHandoff(
    block: (0..<4096).map { bootInfoByte(info, offset: UInt64($0)) },
    map: map, blockAddress: 0x10000, mapAddress: 0x12000)
}

private func admitFramebufferHandoff(
  _ fixture: HostedFramebufferHandoff, into composition: inout EarlyBootComposition
) -> Bool {
  let history = [TarwinTrainVersion.current]
  return fixture.block.withUnsafeBytes { block in
    fixture.map.withUnsafeBytes { map in
      history.withUnsafeBufferPointer { trains in
        if case .success = composition.admitHandoff(
          block: block, at: fixture.blockAddress,
          map: map, at: fixture.mapAddress,
          currentTrain: .current, trainHistory: trains)
        { return true }
        return false
      }
    }
  }
}

private func framebufferVerdict(_ holds: Bool) -> String {
  holds ? "completed-passed" : "completed-failed"
}

/// Run the positive and contradictory-aperture admissions on one displayed
/// framebuffer. The pixel assertions count machine display state before and
/// after production writes; they never assume a particular glyph font.
private func hostedFramebufferConsoleSequence(
  _ machine: HostedMachine
) -> (
  installed: Bool, handoffAdmitted: Bool, productionRendering: Bool,
  exactApertureRequired: Bool
) {
  guard let mode = HostedFramebufferMode(width: 72, height: 32, stride: 80, format: .blueGreenRed),
    machine.resetDomain.installFramebuffer(mode: mode, physicalBase: 0x7000_0000) != nil
  else { return (false, false, false, false) }

  let positive = framebufferHandoff(
    width: 72, height: 32, stride: 80, format: .blueGreenRed,
    physicalBase: 0x7000_0000, security: 2)
  var composition = EarlyBootComposition()
  guard admitFramebufferHandoff(positive, into: &composition),
    case .success(.some(var console)) = admitHostedFramebufferConsole(
      machine: machine, composition: &composition)
  else { return (true, false, false, false) }

  guard let framebuffer = machine.resetDomain.framebuffer else {
    return (true, true, false, false)
  }
  let initiallyBlank = framebuffer.countPixels(in: framebuffer.displayArea, otherThan: .black) == 0
  let firstWrite = console.write("A")
  console.orderingBarrier()
  guard let afterFirst = framebuffer.countPixels(
    in: framebuffer.displayArea, otherThan: .black)
  else { return (true, true, false, false) }
  let firstNeighborBlank = framebuffer.pixel(x: 6, y: 0) == .black
    && framebuffer.pixel(x: 0, y: 8) == .black
  let secondWrite = console.write("B")
  console.orderingBarrier()
  guard let afterSecond = framebuffer.countPixels(
    in: framebuffer.displayArea, otherThan: .black)
  else { return (true, true, false, false) }
  let productionRendering = initiallyBlank && firstWrite && secondWrite
    && afterFirst > 0 && afterSecond > afterFirst && firstNeighborBlank

  let contradictory = framebufferHandoff(
    width: 72, height: 32, stride: 80, format: .blueGreenRed,
    physicalBase: 0x7000_1000, security: 2)
  var contradictingComposition = EarlyBootComposition()
  let contradictionAdmitted = admitFramebufferHandoff(
    contradictory, into: &contradictingComposition)
  var exactApertureRequired = false
  if contradictionAdmitted {
    switch admitHostedFramebufferConsole(
      machine: machine, composition: &contradictingComposition)
    {
    case .failure(.describedApertureUnavailable):
      exactApertureRequired = true
    default:
      exactApertureRequired = false
    }
  }
  exactApertureRequired = exactApertureRequired
    && framebuffer.countPixels(in: framebuffer.displayArea, otherThan: .black) == afterSecond
  return (true, true, productionRendering, exactApertureRequired)
}

func makeHostedFramebufferConsoleCase() -> HostedCase {
  HostedCase(
    key: "hosted.boot.framebuffer-console", suite: HostedSuiteName.bootUpdate,
    title: "production debug framebuffer console over the hosted aperture"
  ) { context in
    let observed = hostedFramebufferConsoleSequence(context.machine)
    let rows = [
      "framebuffer-console\tfirmware-display-installed\t" + framebufferVerdict(observed.installed),
      "framebuffer-console\tproduction-handoff-admitted\t" + framebufferVerdict(observed.handoffAdmitted),
      "framebuffer-console\tproduction-renderer-pixels\t" + framebufferVerdict(observed.productionRendering),
      "framebuffer-console\texact-physical-aperture-required\t" + framebufferVerdict(observed.exactApertureRequired),
    ]
    let holds = observed.installed && observed.handoffAdmitted
      && observed.productionRendering && observed.exactApertureRequired
    let row = "boot-behavior\tframebuffer-console-production-chain\t" + framebufferVerdict(holds)
    return holds
      ? .passed(
        "the production debug console drew only through the exact hosted framebuffer aperture",
        rows: rows + [row])
      : .failed(
        "the hosted framebuffer console violated admission or aperture ownership",
        rows: rows + [row])
  }
}
