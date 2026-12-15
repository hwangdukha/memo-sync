import 'package:flutter/foundation.dart';
import 'package:workmanager/workmanager.dart';

import 'services.dart';

/// 안드로이드 백그라운드 동기화. 앱이 꺼져 있어도 약 15분마다(OS가 정하는 시점) 동기화합니다.
@pragma('vm:entry-point')
void callbackDispatcher() {
  Workmanager().executeTask((task, inputData) async {
    try {
      final s = await Services.create();
      await s.sync.requestSync();
    } catch (e) {
      debugPrint('백그라운드 동기화 실패: $e');
    }
    return true;
  });
}

Future<void> registerBackgroundSync() async {
  try {
    await Workmanager().initialize(callbackDispatcher);
    await Workmanager().registerPeriodicTask(
      'memo-sync-periodic',
      'sync',
      frequency: const Duration(minutes: 15),
      constraints: Constraints(networkType: NetworkType.connected),
      existingWorkPolicy: ExistingPeriodicWorkPolicy.keep,
    );
  } catch (e) {
    debugPrint('백그라운드 동기화 등록 실패: $e');
  }
}
