/// Opens the app's PowerSync-managed SQLite file.
///
/// It holds everything that syncs; device-local tables live in the Drift
/// database next to it.
library;

import 'package:powersync/powersync.dart';

import '../../data/app_data_folder.dart';
import 'powersync_schema.dart';

Future<PowerSyncDatabase> openPowerSyncDatabase() async {
  final path = (await appDataPaths()).powerSyncDatabase;
  final db = PowerSyncDatabase(schema: appSchema, path: path);
  await db.initialize();
  return db;
}
