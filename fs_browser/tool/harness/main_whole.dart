import 'shim.dart';
import 'whole.dart' as t;

Future<void> main() async {
  t.main();
  await runAll();
}
