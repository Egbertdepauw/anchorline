import 'package:drift/drift.dart' show QueryExecutor, QueryInterceptor;

/// Records the SQL of every select sent to a Drift database, for tests that
/// assert a table is not read.
class SelectRecorder extends QueryInterceptor {
  SelectRecorder(this.queries);
  final List<String> queries;

  @override
  Future<List<Map<String, Object?>>> runSelect(
      QueryExecutor e, String statement, List<Object?> args) {
    queries.add(statement);
    return super.runSelect(e, statement, args);
  }
}
