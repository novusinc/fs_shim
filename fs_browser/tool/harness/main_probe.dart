import 'probe.dart' as t;
import 'shim.dart';

Future<void> main() async {
  t.main();
  await runAll();
}
