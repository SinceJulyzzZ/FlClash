import 'dart:async';

import 'package:fl_clash/common/common.dart';

sealed class RunDispatch {}

enum DispatchPhase implements RunDispatch { stop, start, paused, sent, stopped }

class RunRequest {
  RunRequest({this.phase = DispatchPhase.start, this.revision});

  RunDispatch phase;
  int? revision;
  bool terminalConsumed = false;

  bool get running =>
      phase != DispatchPhase.stop && phase != DispatchPhase.stopped;
}

class Preparation {
  Preparation(this.target);

  RunRequest? target;
  final ended = Completer<void>();
}

typedef RunMark = ({
  Object? request,
  DateTime? confirmedStart,
  bool settled,
  bool idle,
});

class RunLedger {
  RunLedger(Object Function() _);

  final listener = SerialTaskScheduler();
  RunRequest? latest;
  RunRequest? restoring;
  Preparation? preparing;

  RunRequest? operationOwner(int operation, int? control) {
    final revision = control ?? operation;
    if (restoring?.revision == revision) return restoring;
    return latest?.revision == revision ? latest : null;
  }

  bool isCurrent(RunRequest request) => identical(latest, request);

  bool observedStop(RunRequest run) => false;
}
