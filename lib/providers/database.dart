import 'dart:async';

import 'package:collection/collection.dart';
import 'package:fl_clash/common/common.dart';
import 'package:fl_clash/database/database.dart';
import 'package:fl_clash/enum/enum.dart';
import 'package:fl_clash/models/models.dart';
import 'package:prism_ui/banner.dart';
import 'package:riverpod_annotation/riverpod_annotation.dart';

part 'generated/database.g.dart';

Future<void> _persistOptimistically<T>(
  T previous,
  T next,
  T Function() read,
  void Function(T value) write,
  FutureOr<void> Function() action,
) async {
  write(next);
  try {
    await action();
  } catch (e, s) {
    if (identical(read(), next)) {
      write(previous);
    }
    Error.throwWithStackTrace(e, s);
  }
}

void _reportReread(Object error, StackTrace stackTrace) {
  commonPrint.log(
    'Database read-back failed: ${compactError(error)}, $stackTrace',
    logLevel: LogLevel.warning,
  );
}

void _reportOptimisticFailure(Object error, StackTrace stackTrace) {
  commonPrint.log(
    'Optimistic database write failed: ${compactError(error)}, $stackTrace',
    logLevel: LogLevel.warning,
  );
  dialogs.showBanner(
    currentAppLocalizations.databaseWriteFailedTip,
    level: BannerLevel.error,
  );
}

class _Writes {
  final void Function() _reread;
  var _pending = 0;
  var _started = 0;
  var _missed = false;

  _Writes(this._reread);

  bool get idle => _pending == 0;

  int get started => _started;

  bool admit({int? since}) {
    _missed |= !idle;
    return idle && (since == null || since == _started);
  }

  Future<void> track(Future<void> Function() write) async {
    _pending++;
    _started++;
    try {
      await write();
    } finally {
      _pending--;
      if (idle && _missed) {
        _missed = false;
        _reread();
      }
    }
  }
}

@riverpod
Stream<List<Profile>> profilesStream(Ref ref) {
  return database.profilesDao.query().watch();
}

@Riverpod(keepAlive: true)
class Profiles extends _$Profiles {
  late final _writes = _Writes(_reread);

  @override
  List<Profile> build() {
    ref.listen(profilesStreamProvider, (_, next) {
      if (_writes.admit()) {
        state = next.value ?? [];
      }
    });
    return ref.read(profilesStreamProvider).value ?? [];
  }

  void _reread() {
    database.profilesDao.query().get().then((rows) {
      if (ref.mounted && _writes.admit()) {
        state = rows;
      }
    }, onError: _reportReread);
  }

  void _optimistic(List<Profile> next, FutureOr<void> Function() action) {
    unawaited(
      _optimisticAsync(next, action).catchError(_reportOptimisticFailure),
    );
  }

  var _queue = Future<void>.value();

  Future<void> _serial(Future<void> Function() write) {
    final run = _queue.then((_) => write());
    _queue = run.then<void>((_) {}, onError: (Object _) {});
    return run;
  }

  Future<void> _putLatest(Iterable<int> ids) async {
    for (final id in ids) {
      if (state.getProfile(id) case final profile?) {
        await database.profiles.put(profile.toCompanion());
      }
    }
  }

  Future<void> _optimisticAsync(
    List<Profile> next,
    FutureOr<void> Function() action,
  ) {
    return _writes.track(
      () => _persistOptimistically(
        state,
        next,
        () => state,
        (v) => state = v,
        action,
      ),
    );
  }

  Profile labeled(Profile profile) => state.optimizeLabel(profile);

  void put(Profile profile) {
    final newProfile = labeled(profile);
    final previous = state.getProfile(profile.id);
    final next = previous == null
        ? ([...state]..insert(
            lowerBound(state, newProfile, compare: ProfilesDao.compare),
            newProfile,
          ))
        : state.copyAndPut(newProfile, (item) => item.id == newProfile.id);
    _optimistic(next, () => _serial(() => _putLatest([newProfile.id])));
  }

  Future<void> del(int id) {
    return _optimisticAsync(
      state.where((e) => e.id != id).toList(),
      () => _serial(() => database.profiles.remove((t) => t.id.equals(id))),
    );
  }

  void updateProfile(int profileId, Profile Function(Profile profile) builder) {
    final index = state.indexWhere((element) => element.id == profileId);
    if (index == -1) return;
    final newProfile = builder(state[index]);
    if (newProfile == state[index]) return;
    final next = List<Profile>.from(state);
    next[index] = newProfile;
    _optimistic(next, () => _serial(() => _putLatest([profileId])));
  }

  void reorder(List<Profile> profiles) {
    final next = List<Profile>.from(profiles);
    final moved = <int>[];
    next.forEachIndexed((index, item) {
      if (item.order != index) {
        next[index] = item.copyWith(order: index);
        moved.add(item.id);
      }
    });
    _optimistic(
      next,
      () => _serial(() => database.transaction(() => _putLatest(moved))),
    );
  }

  @override
  bool updateShouldNotify(List<Profile> previous, List<Profile> next) {
    return !profileListEquality.equals(previous, next);
  }
}
