import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mobile_flutter/application/providers.dart';
import 'package:mobile_flutter/infrastructure/platform/isolated_space_channel.dart';
import 'package:mobile_flutter/presentation/screens/isolated/isolated_apps_screen.dart';

void main() {
  Future<void> pump(WidgetTester tester, _FakeChannel channel) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: [isolatedSpaceChannelProvider.overrideWithValue(channel)],
        child: const MaterialApp(home: IsolatedAppsScreen()),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('offers to create the space when there is none', (tester) async {
    final channel = _FakeChannel(hasSpace: false);
    await pump(tester, channel);

    expect(find.text('Importar aplicación'), findsNothing);
    await tester.scrollUntilVisible(find.text('Crear espacio aislado'), 200);
    await tester.tap(find.text('Crear espacio aislado'));
    await tester.pumpAndSettle();

    expect(channel.calls, ['createSpace']);
  });

  testWidgets('clones an installed app through "Importar aplicación"', (
    tester,
  ) async {
    final channel = _FakeChannel(
      clones: const [IsolatedApp(packageName: 'com.facebook', label: 'Facebook')],
    );
    await pump(tester, channel);
    expect(find.text('Facebook'), findsOneWidget);

    await tester.tap(find.text('Importar aplicación'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Desde mis apps instaladas'));
    await tester.pumpAndSettle();

    expect(find.text('Ya está clonada'), findsOneWidget);
    await tester.tap(find.text('WhatsApp'));
    await tester.pumpAndSettle();

    expect(channel.calls, ['clone:com.whatsapp']);
  });

  testWidgets('imports an APK file', (tester) async {
    final channel = _FakeChannel();
    await pump(tester, channel);

    await tester.tap(find.text('Importar aplicación'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Desde un archivo APK'));
    await tester.pumpAndSettle();

    expect(channel.calls, ['importApk']);
  });

  testWidgets('opens a hidden clone when tapped', (tester) async {
    final channel = _FakeChannel(
      clones: const [
        IsolatedApp(packageName: 'com.whatsapp', label: 'WhatsApp', frozen: true),
      ],
    );
    await pump(tester, channel);

    await tester.tap(find.text('WhatsApp'));
    await tester.pumpAndSettle();

    expect(channel.calls, ['launch:com.whatsapp']);
  });

  testWidgets('hidden mode is on by default and can be turned off', (
    tester,
  ) async {
    final channel = _FakeChannel();
    await pump(tester, channel);
    expect(find.byTooltip('Congelar todas'), findsNothing);

    await tester.tap(find.text('Modo oculto'));
    await tester.pumpAndSettle();

    expect(channel.calls, ['hidden:false']);
  });
}

class _FakeChannel extends IsolatedSpaceChannel {
  _FakeChannel({this.hasSpace = true, this.clones = const []});

  final bool hasSpace;
  final List<IsolatedApp> clones;
  final calls = <String>[];

  @override
  Future<IsolatedSpaceStatus> status() async => IsolatedSpaceStatus(
    supported: true,
    hasSpace: hasSpace,
    canCreate: !hasSpace,
  );

  @override
  Future<List<IsolatedApp>> listClones() async => clones;

  @override
  Future<List<IsolatedApp>> listPersonalApps() async => const [
    IsolatedApp(packageName: 'com.facebook', label: 'Facebook'),
    IsolatedApp(packageName: 'com.whatsapp', label: 'WhatsApp'),
  ];

  @override
  Future<bool> createSpace() async {
    calls.add('createSpace');
    return false;
  }

  @override
  Future<bool> cloneApp(String packageName) async {
    calls.add('clone:$packageName');
    return true;
  }

  @override
  Future<bool> importApk() async {
    calls.add('importApk');
    return true;
  }

  @override
  Future<bool> setFrozen(List<String> packageNames, bool frozen) async {
    calls.add('${frozen ? 'freeze' : 'unfreeze'}:${packageNames.join(',')}');
    return true;
  }

  @override
  Future<bool> setHiddenMode(bool hidden) async {
    calls.add('hidden:$hidden');
    return true;
  }

  @override
  Future<bool> launchClone(String packageName) async {
    calls.add('launch:$packageName');
    return true;
  }
}
