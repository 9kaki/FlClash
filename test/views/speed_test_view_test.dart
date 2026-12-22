import 'package:fl_clash/common/speed_test.dart';
import 'package:fl_clash/providers/providers.dart';
import 'package:fl_clash/state.dart';
import 'package:fl_clash/views/dashboard/widgets/traffic.dart';
import 'package:fl_clash/views/speed_test.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../helpers/core_mocks.dart';
import '../helpers/host_scaffold.dart';
import '../helpers/test_app.dart';
import '../helpers/test_profiles.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late ProviderContainer container;

  setUp(() {
    container = ProviderContainer(
      overrides: [
        profilesProvider.overrideWith(TestProfiles.new),
        coreHandlerProvider.overrideWithValue(coreMocks().controller),
      ],
    );
    globalState.container = container;
  });

  tearDown(() => container.dispose());

  Future<void> pumpPage(WidgetTester tester, Widget child) async {
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: TestApp(child: child),
      ),
    );
    await tester.pumpAndSettle();
  }

  test('a sample keeps the values the previous phase measured', () {
    const sample = SpeedTestSample(
      phase: SpeedTestPhase.latency,
      latency: 24,
      jitter: 3,
    );
    final next = sample.copyWith(phase: SpeedTestPhase.download, speed: 1e6);
    expect(next.phase, SpeedTestPhase.download);
    expect(next.latency, 24);
    expect(next.jitter, 3);
    expect(next.speed, 1e6);
    expect(sample.phase, SpeedTestPhase.latency);
  });

  testWidgets('the page shows its results and the outbound row', (
    tester,
  ) async {
    await pumpPage(tester, const SpeedTestView());
    expect(find.text('Results'), findsOneWidget);
    expect(find.text('Download'), findsOneWidget);
    expect(find.text('Upload'), findsOneWidget);
    expect(find.text('Jitter'), findsOneWidget);
    expect(find.byType(SpeedTestView), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('tapping the network speed card opens the test page', (
    tester,
  ) async {
    await pumpPage(
      tester,
      HostScaffold(body: ListView(children: const [NetworkSpeedCard()])),
    );
    await tester.tap(find.byType(NetworkSpeedCard));
    await tester.pumpAndSettle();
    expect(find.byType(SpeedTestView), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
