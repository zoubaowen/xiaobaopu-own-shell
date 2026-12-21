import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:fqapp/services/player_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('旧版共享倍速在升级后重置为 1.0x，且只重置一次', () async {
    SharedPreferences.setMockInitialValues({
      'player_playback_rate': 2.0,
      'listen_playback_rate': 1.25,
    });
    await PlayerPreferences.resetLegacyPlaybackRateOnce();

    expect(await PlayerPreferences.loadPlaybackRate(), 1.0);
    expect(await PlayerPreferences.loadListenPlaybackRate(), 1.25);

    // 用户之后主动选择视频倍速，不应在下次启动被迁移再次重置。
    await PlayerPreferences.savePlaybackRate(1.5);
    await PlayerPreferences.resetLegacyPlaybackRateOnce();
    expect(await PlayerPreferences.loadPlaybackRate(), 1.5);
  });

  test('视频与听书倍速互不影响', () async {
    SharedPreferences.setMockInitialValues({});
    expect(await PlayerPreferences.loadPlaybackRate(), 1.0);
    expect(await PlayerPreferences.loadListenPlaybackRate(), 1.0);

    await PlayerPreferences.saveListenPlaybackRate(2.0);
    expect(await PlayerPreferences.loadListenPlaybackRate(), 2.0);
    expect(await PlayerPreferences.loadPlaybackRate(), 1.0);

    await PlayerPreferences.savePlaybackRate(1.25);
    expect(await PlayerPreferences.loadListenPlaybackRate(), 2.0);
    expect(await PlayerPreferences.loadPlaybackRate(), 1.25);
  });
}
