/// Connection parameters sent to PowerSync on every connect. The Sync Streams
/// in `infra/powersync-sync-streams.yaml` read them via `connection.parameter()`.
///
/// `dc_engines` says which dive-computer engines this build can read:
///   * 1 = "this build reads Shearwater only". Rows with `dc_family` set
///     (libdivecomputer dives) are not sent to it.
///   * 2 = builds that also read libdivecomputer dives. Sent since the first
///     code that creates libdivecomputer dives (LibdcDownloadSource); the
///     server-side libdc_dives stream is deployed, and the Subsurface writer
///     here skips or merges them.
/// Builds older than this parameter send nothing, so they never match the gate.
const Map<String, Object> kSyncConnectionParams = {'dc_engines': 2};
