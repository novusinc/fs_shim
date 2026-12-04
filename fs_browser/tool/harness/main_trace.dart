import 'shim.dart';
import 'trace.dart' as t;

Future<void> main() async {
  t.main();
  await runAll();
}
