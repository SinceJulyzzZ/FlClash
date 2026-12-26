import 'package:fl_clash/core/api/dto.dart';
import 'package:fl_clash/core/api/mapping.dart';
import 'package:fl_clash/enum/enum.dart';
import 'package:flutter_test/flutter_test.dart';

import 'schema_core.dart';

typedef _Vocabulary = ({Set<String> known, String? Function(String wire) read});

/// [values] as Dart reads them from the wire, by name unless [parse] says
/// otherwise: [known] leaves out [fallback], the value of a string this build
/// does not know.
_Vocabulary _enum<T extends Enum>(
  List<T> values, {
  T? Function(String wire)? parse,
  String Function(T value)? wire,
  T? fallback,
}) {
  String wireOf(T value) => wire?.call(value) ?? value.name;
  final byName = values.asNameMap();
  return (
    known: {
      for (final value in values)
        if (value != fallback) wireOf(value),
    },
    read: (name) => switch (parse?.call(name) ?? byName[name]) {
      final T value => wireOf(value),
      null => null,
    },
  );
}

/// Each closed set of strings of the schema that Dart reads into an enum, by
/// its name in `$defs`.
final Map<String, _Vocabulary> _vocabularies = {
  'StatsView': _enum(StatsView.values),
  'EngineState': _enum(
    EngineState.values,
    parse: EngineState.parse,
    fallback: EngineState.unknown,
  ),
  'FaultService': _enum(
    FaultService.values,
    parse: FaultService.parse,
    fallback: FaultService.unknown,
  ),
  'FaultReason': _enum(
    FaultReason.values,
    parse: FaultReason.parse,
    wire: (reason) => reason.wire,
  ),
  'LogLevel': _enum(
    LogLevel.values,
    parse: (name) => logOf(LogEntry(level: name, time: 0, text: '')).logLevel,
  ),
  'ProviderKind': _enum(ProviderKindDto.values, parse: ProviderKindDto.parse),
  'TunnelMode': _enum(Mode.values),
  'ConnectionFailureKind': _enum(ConnectionFailureKind.values),
  'ConnectionEndReason': _enum(ConnectionEndReason.values),
  'ResourceKind': _enum(ResourceKind.values),
  'ResourcePhase': _enum(ResourcePhase.values),
  'ChangeOrigin': _enum(ChangeOrigin.values),
};

/// Each union of the schema whose branches Dart tells apart, and whether it
/// read a branch as the one it is.
final Map<String, bool Function(Json branch)> _unions = {
  'CoreEvent': (branch) => CoreEventDto.fromJson(branch) is! UnknownCoreEvent,
  'StateChangeKind': (branch) => switch (StateChangedEvent.fromJson({
    'seq': 1,
    'origin': 'host',
    'change': branch,
  })) {
    StateChangedEvent(:final change) => change is! UnknownStateChange,
    _ => false,
  },
};

/// Closed sets and unions Dart keeps as the wire's own string or never reads:
/// a value it does not know reaches the views as text, not as a decode.
const _keptAsText = {
  'DelayRunEvent',
  'FindProcessMode',
  'Network',
  'MeshState',
  'MeshPath',
  'MeshLogin',
  'MitmResourceState',
  'MitmStatus',
  'MitmKind',
  'MitmLineView',
  'MitmArgumentKind',
  'MitmModulePolicy',
  'MitmIssueKind',
  'MitmUrlAction',
  'MitmPhase',
  'MitmHeaderAction',
  'MitmDataType',
  'MitmScriptKind',
  'MitmModuleFormat',
  'MitmResourceKind',
  'MitmIgnoreReason',
  'MitmFetchFailureReason',
  'MitmAnswer',
  'MitmModuleOff',
  'MitmModuleProblem',
  'MitmRuleSetSource',
  'ErrorData',
  'Output',
  'TunSource',
  'ApplySource',
};

/// Compares what Dart read, in the answer's own keys, with the answers it was
/// read from, and keeps which keys the answers had.
void main() {
  final schema = ApiSchema.load();
  final definitions = schema.choiceDefinitions;

  test('every closed set and union of the schema is read here or named', () {
    expect(
      {
        ...definitions.closed,
        ...definitions.unions,
      }.difference({..._vocabularies.keys, ..._unions.keys, ..._keptAsText}),
      isEmpty,
      reason: 'a closed set or union the schema gained that nothing reads',
    );
    expect(_vocabularies.keys.toSet().difference(definitions.closed), isEmpty);
    expect(_unions.keys.toSet().difference(definitions.unions), isEmpty);
    expect(
      _keptAsText.difference({...definitions.closed, ...definitions.unions}),
      isEmpty,
    );
  });

  group('Dart knows every value of', () {
    for (final MapEntry(key: name, value: vocabulary)
        in _vocabularies.entries) {
      test(name, () {
        final values = schema.closedStrings({r'$ref': '#/\$defs/$name'})!;
        expect(vocabulary.known, values);
        for (final value in values) {
          expect(vocabulary.read(value), value);
        }
      });
    }
  });

  group('Dart tells apart every branch of', () {
    for (final MapEntry(key: name, value: reads) in _unions.entries) {
      test(name, () {
        final alternatives = schema.alternativesOf(name);
        for (final (index, alternative) in alternatives.indexed) {
          final branch =
              schema.generate(alternative, full: true, rotation: Rotation())!
                  as Json;
          expect(reads(branch), isTrue, reason: 'branch $index: $branch');
        }
      });
    }
  });
}
