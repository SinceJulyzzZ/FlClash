import 'package:fl_clash/core/core.dart';
import 'package:fl_clash/providers/action.dart';
import 'package:riverpod_annotation/riverpod_annotation.dart';

part 'generated/core.g.dart';

@Riverpod(keepAlive: true)
CoreController coreHandler(Ref ref) =>
    coreController
      ..helperDemand = () =>
          ref.read(setupActionProvider.notifier).helperDemand();

@Riverpod(keepAlive: true)
bool separateCore(Ref ref) => true;

@Riverpod(keepAlive: true)
CoreStateSync coreStateSync(Ref ref) => CoreStateSync();

@Riverpod(keepAlive: true)
ProxyWorker proxyWorker(Ref ref) {
  final worker = ProxyWorker();
  ref.onDispose(worker.close);
  return worker;
}
