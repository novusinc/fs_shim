import 'shim.dart';
import 'stress.dart' as t;

Future<void> main() async {
  t.main();
  await runAll();
}
