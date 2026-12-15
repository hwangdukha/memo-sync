import 'dart:io';

import 'account.dart';
import 'remote.dart';
import 'store.dart';
import 'sync.dart';

/// 앱 전체에서 함께 쓰는 것들
class Services {
  Services._(this.store, this.account, this.sync);

  final Store store;
  final Account account;
  final SyncEngine sync;

  static Future<Services> create({Directory? root}) async {
    final dir = root ?? await Store.defaultRoot();
    final store = await Store.open(dir);
    final account = Account(dir);
    await account.init();
    final sync = SyncEngine(store, WebDavStore(() => account.credentials), account);
    return Services._(store, account, sync);
  }
}
