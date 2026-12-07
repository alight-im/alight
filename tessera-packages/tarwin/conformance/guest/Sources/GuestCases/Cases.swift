import GuestSuite

/// Every on-target case this image can execute. The plan decides which run
/// and in what order; a plan key absent from here gets no frame.
public func guestCases() -> [GuestCase] {
  var cases: [GuestCase] = []
  cases.append(contentsOf: limitCases())
  cases.append(contentsOf: objectAndIPCCases())
  cases.append(contentsOf: synchronousIPCCases())
  cases.append(contentsOf: schedulingCases())
  cases.append(contentsOf: timeCases())
  cases.append(contentsOf: allocatorCases())
  cases.append(contentsOf: memoryCases())
  cases.append(contentsOf: probeCases())
  cases.append(contentsOf: nativeProbeCases())
  cases.append(contentsOf: loaderCases())
  cases.append(contentsOf: securityCases())
  cases.append(contentsOf: traceCases())
  cases.append(contentsOf: debugDumpCases())
  cases.append(contentsOf: debugStopCases())
  cases.append(contentsOf: gpuCases())
  cases.append(contentsOf: gpuDoorbellCases())
  cases.append(contentsOf: powerCases())
  cases.append(contentsOf: deviceCases())
  cases.append(contentsOf: deviceRestartCases())
  cases.append(contentsOf: deviceHotPlugCases())
  cases.append(contentsOf: bootAndUpdateCases())
  cases.append(contentsOf: systemCallCases())
  cases.append(contentsOf: networkCases())
  cases.append(contentsOf: storageCases())
  cases.append(contentsOf: hypervisorCases())
  return cases
}
