import 'dart:convert';
import 'dart:io';

import 'package:fl_clash/common/common.dart';
import 'package:fl_clash/common/managed_script.dart';
import 'package:fl_clash/enum/enum.dart';
import 'package:fl_clash/models/models.dart';
import 'package:fl_clash/providers/providers.dart';
import 'package:fl_clash/state.dart';
import 'package:fl_clash/views/config/managed_mode.dart';
import 'package:fl_clash/views/config/managed_options.dart';
import 'package:fl_clash/widgets/widgets.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../helpers/app_paths.dart';
import '../helpers/test_app.dart';
import '../helpers/test_profiles.dart';

const _icon =
    'data:image/png;base64,'
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==';

const _script = '''
// @version 7
var ruleOptionsEnable = { "手动选择": true, "Emby": true, "极简模式": false };
function main(config) { return config; }
''';

/// The probe's own answer, as the script engine would hand it back.
String _probeAnswer({Map<String, String> icons = const {'Emby': _icon}}) {
  return json.encode({
    '__flclashRuleOptions': {
      'options': {'手动选择': true, 'Emby': true, '极简模式': false},
      'icons': icons,
      'groups': ['手动选择', 'Emby'],
    },
  });
}

Profile _profile(int id, String label) => Profile(
  id: id,
  type: ProfileType.url,
  label: label,
  url: 'https://$id.example.com/sub',
  autoUpdateDuration: defaultUpdateDuration,
);

Profile _bundle(int id) => Profile(
  id: id,
  label: '合并订阅A',
  autoUpdateDuration: defaultUpdateDuration,
  bundle: const ProfileBundle(members: [BundleMember(id: 1)]),
);

Future<void> _saveManagedScript(String content) async {
  await ManagedScript.setScript(1);
  final file = File(await appPath.getScriptPath('1'));
  await file.parent.create(recursive: true);
  await file.writeAsString(content);
}

void main() {
  late ProviderContainer container;

  ProviderContainer profilesContainer(List<Profile> profiles) {
    final local = ProviderContainer(
      overrides: [
        profilesProvider.overrideWith(() => TestProfiles(profiles)),
        viewSizeProvider.overrideWithBuild((_, _) => const Size(1000, 1200)),
      ],
    );
    globalState.container = local;
    addTearDown(local.dispose);
    return local;
  }

  setUp(() async {
    final home = Directory.systemTemp.createTempSync('managed_options');
    addTearDown(() {
      try {
        home.deleteSync(recursive: true);
      } on FileSystemException {
        // Windows holds the script file open a moment longer than the test.
      }
    });
    await useAppPaths(home);
    await _saveManagedScript(_script);
    scriptEvaluator =
        ({required String script, required String config}) async =>
            _probeAnswer();
    container = ProviderContainer(
      overrides: [
        profilesProvider.overrideWith(() => TestProfiles(const [])),
        viewSizeProvider.overrideWithBuild((_, _) => const Size(1000, 1200)),
      ],
    );
    globalState.container = container;
    addTearDown(container.dispose);
  });

  tearDown(() => scriptEvaluator = null);

  void sizeView(WidgetTester tester, {Size size = const Size(1000, 1200)}) {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
  }

  Future<void> pumpFrames(WidgetTester tester, {int frames = 12}) async {
    for (var i = 0; i < frames; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
  }

  Future<void> settle(WidgetTester tester, Finder finder) async {
    for (var i = 0; i < 40; i++) {
      if (finder.evaluate().isNotEmpty) {
        return;
      }
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump();
    }
  }

  testWidgets('the switches are the ones the hosted script declares', (
    tester,
  ) async {
    sizeView(tester);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: const TestApp(child: ManagedOptionsView()),
      ),
    );
    await settle(tester, find.text('Emby'));
    await tester.pumpAndSettle();

    final l10n = currentAppLocalizations;
    expect(find.text(l10n.ruleOptionsGroups), findsOne);
    expect(find.text(l10n.ruleOptionsOthers), findsOne);
    expect(find.text('手动选择'), findsOne);
    expect(find.text('Emby'), findsOne);
    expect(find.text('极简模式'), findsOne);
    expect(find.byType(CommonTargetIcon), findsOne);
    expect(find.byType(Switch), findsNWidgets(3));
    expect(tester.takeException(), null);
  });

  testWidgets('draws the script emoji icon on a switch', (tester) async {
    await tester.runAsync(() => _saveManagedScript('$_script\n// emoji icons'));
    scriptEvaluator =
        ({required String script, required String config}) async =>
            _probeAnswer(icons: const {'Emby': '🇯🇵'});
    sizeView(tester);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: const TestApp(child: ManagedOptionsView()),
      ),
    );
    await settle(tester, find.text('Emby'));
    await pumpFrames(tester);

    expect(
      find.byWidgetPredicate(
        (widget) => widget is EmojiText && widget.text == '🇯🇵',
      ),
      findsOne,
    );
    expect(find.byType(CommonTargetIcon), findsNothing);
    expect(tester.takeException(), null);
  });

  testWidgets('a merge editor opens the same switches', (tester) async {
    final local = profilesContainer([_bundle(9)]);
    sizeView(tester, size: const Size(400, 900));
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: local,
        child: const TestApp(child: ManagedScriptSection(profileId: 9)),
      ),
    );
    await settle(tester, find.text(currentAppLocalizations.ruleOptions));
    await pumpFrames(tester);

    await tester.tap(find.text(currentAppLocalizations.ruleOptions));
    await pumpFrames(tester);
    await settle(tester, find.text('手动选择'));
    await pumpFrames(tester);

    expect(find.byType(ManagedOptionsView), findsOne);
    expect(find.text('Emby'), findsOne);
    expect(tester.takeException(), null);
  });

  testWidgets('the page shows the switches the store holds', (tester) async {
    await tester.runAsync(() => ManagedScript.setOptions({'Emby': false}));
    container.invalidate(managedOptionsProvider);

    sizeView(tester);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: const TestApp(child: ManagedOptionsView()),
      ),
    );
    await settle(tester, find.text('Emby'));
    await pumpFrames(tester);

    final switches = tester.widgetList<Switch>(find.byType(Switch)).toList();
    expect(switches, hasLength(3));
    expect(switches[0].value, isTrue);
    expect(switches[1].value, isFalse);
    expect(tester.takeException(), null);
  });

  testWidgets('a subscription reads its own groups, a merge the hosted ones', (
    tester,
  ) async {
    await tester.runAsync(() async {
      final path = await appPath.getProfilePath('1');
      await File(path).create(recursive: true);
      await File(path).writeAsString('''
proxy-groups:
  - name: 地区组
    type: select
    proxies: [DIRECT]
''');
    });
    final local = profilesContainer([_profile(1, '机场甲'), _bundle(9)]);
    sizeView(tester);

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: local,
        child: const TestApp(child: ManagedOptionsView(profileId: 1)),
      ),
    );
    await settle(tester, find.text('地区组'));
    await pumpFrames(tester);

    expect(find.text('地区组'), findsOne);
    expect(find.text('Emby'), findsNothing);

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: local,
        child: const TestApp(child: ManagedOptionsView(profileId: 9)),
      ),
    );
    await settle(tester, find.text('Emby'));
    await pumpFrames(tester);

    expect(find.text('Emby'), findsOne);
    expect(find.text('地区组'), findsNothing);
    expect(tester.takeException(), null);
  });
}
