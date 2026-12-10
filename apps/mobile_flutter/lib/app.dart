import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'application/providers.dart';
import 'presentation/app_lifecycle_lock_gate.dart';
import 'presentation/navigation/app_router.dart';
import 'presentation/theme/app_theme.dart';

class VaultApp extends ConsumerWidget {
  const VaultApp({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final router = ref.watch(goRouterProvider);
    // The title is what the recent-apps switcher shows.
    final disguised = ref.watch(disguiseEnabledProvider).value ?? false;
    return AppLifecycleLockGate(
      child: MaterialApp.router(
        title: disguised ? 'Calculadora' : 'Bóveda Privada',
        debugShowCheckedModeBanner: false,
        theme: AppTheme.light,
        darkTheme: AppTheme.dark,
        themeMode: ThemeMode.dark,
        routerConfig: router,
      ),
    );
  }
}
