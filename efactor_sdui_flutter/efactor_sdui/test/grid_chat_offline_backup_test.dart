import 'package:efactor_sdui/grid_sdui/grid_chat_offline_backup.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  setUp(() => SharedPreferences.setMockInitialValues(<String, Object>{}));

  test('not available before Circle Connect was opened online', () async {
    expect(await GridChatOfflineBackup.isAvailableFor(1), isFalse);
  });

  test('available only for the account that last opened it', () async {
    await GridChatOfflineBackup.markOpenedOnline(1);
    expect(await GridChatOfflineBackup.isAvailableFor(1), isTrue);
    expect(await GridChatOfflineBackup.isAvailableFor(2), isFalse);

    await GridChatOfflineBackup.markOpenedOnline(2);
    expect(await GridChatOfflineBackup.isAvailableFor(1), isFalse);
    expect(await GridChatOfflineBackup.isAvailableFor(2), isTrue);
  });

  test('never available without a known account', () async {
    await GridChatOfflineBackup.markOpenedOnline(null);
    expect(await GridChatOfflineBackup.isAvailableFor(null), isFalse);
  });

  test('the record uses the prefix that logout clears', () {
    expect(GridChatOfflineBackup.openedUserKey, startsWith('grid.'));
  });

  test('reads JavaScript booleans and rejects everything else', () {
    expect(GridChatOfflineBackup.isTrue(true), isTrue);
    expect(GridChatOfflineBackup.isTrue('true'), isTrue);
    expect(GridChatOfflineBackup.isTrue('"true"'), isTrue);
    for (final value in <Object?>[false, 'false', 'null', '', null, 1]) {
      expect(GridChatOfflineBackup.isTrue(value), isFalse, reason: '$value');
    }
  });
}
