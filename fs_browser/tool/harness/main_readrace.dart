import 'readrace.dart' as t;
import 'shim.dart';

Future<void> main() async {
  t.main();
  await runAll();
}
