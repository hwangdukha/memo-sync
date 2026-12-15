import 'dart:io';

import 'auth.dart';
import 'drive_api.dart';
import 'store.dart';
import 'sync.dart';

/// 앱 전체에서 함께 쓰는 것들
class Services {
  Services._(this.store, this.auth, this.sync);

  final Store store;
  final Auth auth;
  final SyncEngine sync;

  static Future<Services> create({Directory? root}) async {
    final dir = root ?? await Store.defaultRoot();
    final store = await Store.open(dir);
    final auth = Auth.create(dir);
    await auth.init();
    final sync = SyncEngine(store, HttpDriveApi(auth), auth);
    return Services._(store, auth, sync);
  }
}
