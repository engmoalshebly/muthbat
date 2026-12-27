import 'package:sqflite_common_ffi/sqflite_ffi.dart';

Future<Database>? _pulse;

/// Waits, inside `tester.runAsync`, until the database has answered what the
/// screen asked before, then for [milliseconds] more. Every database shares
/// one worker, so an answer to a new question means it is done with the older
/// ones, however slow the machine. A fixed wait alone made tests fail at
/// random on a busy CI runner.
Future<void> databaseAnswer(int milliseconds) async {
  final pulse = await (_pulse ??= databaseFactoryFfi.openDatabase(
    inMemoryDatabasePath,
    // Its own connection: a test closing its in-memory one must not close it.
    options: OpenDatabaseOptions(singleInstance: false),
  ));
  await pulse.rawQuery('SELECT 1');
  await Future<void>.delayed(Duration(milliseconds: milliseconds));
}
