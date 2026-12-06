import TarwinUpdate

/// Choose how to switch from `running` to the train release `metadata`
/// describes, before downloading the release's image objects.
///
/// This is the mirror-discovery form of Tarwin's signed-manifest update-path
/// rule (§29.2, §29.3 and §33.4). TRM1 carries exactly the signed facts the
/// rule consumes: firmware and tarboot changes always reboot through firmware;
/// live activation requires no recorded kernel or system-call-table change and
/// bit-for-bit equality with the running kernel and table; otherwise a soft
/// reboot is possible only when the platform offers one and the release's
/// signed train window contains the train of the running kernel. Discovery
/// evidence never becomes installation trust: the signed train objects are
/// still authenticated before installation.
public func updatePath(release metadata: TrainReleaseMetadata, running: RunningSystem) -> UpdatePath {
  if metadata.firmwareChanged || metadata.tarbootChanged { return .fullReboot }
  if !metadata.kernelChanged, metadata.kernelDigest == running.kernelDigest,
    metadata.systemCallTable == running.systemCallTable
  {
    return .liveActivation
  }
  if running.softRebootAvailable && metadata.trainWindow.contains(running.kernelTrain) {
    return .softReboot
  }
  return .fullReboot
}
