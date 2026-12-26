import 'package:fl_clash/state.dart';
import 'package:fl_clash/ui/icons/icons.dart';
import 'package:fl_clash/widgets/widgets.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../helpers/glyph_finders.dart';
import '../helpers/test_app.dart';

void main() {
  testWidgets('back layers are consumed from inner to outer', (tester) async {
    var innerActive = true;
    var outerActive = true;
    var innerBackCount = 0;
    var outerBackCount = 0;
    var rootBackCount = 0;

    await tester.pumpWidget(
      HostApp(
        builder: (context, child) => wrapAppScopes(context, child!),
        home: PopGuard(
          onPop: (_) {
            rootBackCount++;
            return false;
          },
          child: StatefulBuilder(
            builder: (context, setState) {
              Widget child = const SizedBox();
              if (innerActive) {
                child = BackLayerScope(
                  onBack: () {
                    innerBackCount++;
                    setState(() {
                      innerActive = false;
                    });
                  },
                  child: child,
                );
              }
              if (outerActive) {
                child = BackLayerScope(
                  onBack: () {
                    outerBackCount++;
                    setState(() {
                      outerActive = false;
                    });
                  },
                  child: child,
                );
              }
              return child;
            },
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect((innerBackCount, outerBackCount, rootBackCount), (1, 0, 0));

    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect((innerBackCount, outerBackCount, rootBackCount), (1, 1, 0));

    await tester.binding.handlePopRoute();
    await tester.pump();
    expect((innerBackCount, outerBackCount, rootBackCount), (1, 1, 1));
  });

  testWidgets('disposing a back layer does not invoke its callback', (
    tester,
  ) async {
    final showLayer = ValueNotifier(true);
    addTearDown(showLayer.dispose);
    var backCount = 0;

    await tester.pumpWidget(
      HostApp(
        builder: (context, child) => wrapAppScopes(context, child!),
        home: ValueListenableBuilder(
          valueListenable: showLayer,
          builder: (_, value, _) {
            if (!value) {
              return const SizedBox();
            }
            return BackLayerScope(
              onBack: () {
                backCount++;
              },
              child: const SizedBox(),
            );
          },
        ),
      ),
    );
    await tester.pumpAndSettle();

    showLayer.value = false;
    await tester.pumpAndSettle();

    expect(backCount, 0);
  });

  testWidgets('system back exits search without reaching the root fallback', (
    tester,
  ) async {
    final container = ProviderContainer();
    addTearDown(container.dispose);
    globalState.container = container;
    var rootBackCount = 0;

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: HostApp(
          builder: (context, child) => wrapAppScopes(context, child!),
          home: PopGuard(
            onPop: (_) {
              rootBackCount++;
              return false;
            },
            child: Scaffold(
              title: 'Logs',
              searchState: AppBarSearchState(onSearch: (_) {}),
              body: const SizedBox(),
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.byGlyph(AppGlyphs.search));
    await tester.pumpAndSettle();
    expect(find.byType(TextField), findsOneWidget);

    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();

    expect(find.byType(TextField), findsNothing);
    expect(rootBackCount, 0);
  });

  testWidgets('search cancel closes only its own layer', (tester) async {
    setTestView(tester, _phoneSize);
    await tester.pumpWidget(
      TestApp(
        wrapInProviderScope: true,
        child: Scaffold(
          title: 'Page',
          searchState: AppBarSearchState(onSearch: (_) {}),
          body: const SizedBox.expand(),
        ),
      ),
    );

    await tester.tap(find.byGlyph(AppGlyphs.search));
    await tester.pumpAndSettle();
    final route = ModalRoute.of(tester.element(find.byType(TextField)))!;
    var otherRemoved = false;
    route.addLocalHistoryEntry(
      LocalHistoryEntry(
        impliesAppBarDismissal: false,
        onRemove: () => otherRemoved = true,
      ),
    );

    await tester.tap(find.byTooltip('Cancel'));
    await tester.pumpAndSettle();

    expect(find.byType(TextField), findsNothing);
    expect(otherRemoved, isFalse);
    expect(route.willHandlePopInternally, isTrue);
  });
}

const _phoneSize = Size(412, 915);
