import 'dart:async';
import 'dart:io' show Platform;

import 'package:flutter/services.dart';
import 'package:flutter_tts/flutter_tts.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'own_shell_utils.dart';

const String _ownTtsRateKey = 'own_shell_tts_rate';
const MethodChannel _backgroundChannel = MethodChannel('xbp_shell/tts_bg');

/// 自研独立壳 · 听书 MVP：使用开源 flutter_tts 朗读章节正文（clean-room）。
///
/// 注意：此页不依赖原 GPL 壳的 SystemTts / NativePlayer，也不包含它们的前台服务
/// 或锁屏控制；语音由设备系统 TTS 引擎提供。
class OwnTtsPage extends StatefulWidget {
  const OwnTtsPage({
    super.key,
    required this.title,
    required this.content,
    this.onLoadNext,
  });

  final String title;
  final String content;

  /// 当前章节最后一段读完后调用；返回 null 表示已是最后一章。
  final Future<OwnTtsChapter?> Function()? onLoadNext;

  @override
  State<OwnTtsPage> createState() => _OwnTtsPageState();
}

class _OwnTtsPageState extends State<OwnTtsPage> {
  final FlutterTts _tts = FlutterTts();
  late List<String> _chunks;
  int _index = 0;
  bool _ready = false;
  bool _playing = false;
  String? _error;
  double _rate = 0.5;
  int _session = 0;
  late String _displayTitle;
  bool _loadingNext = false;
  bool _finishedAll = false;
  Timer? _sleepTimer;
  DateTime? _sleepDeadline;
  bool _sleepAtChapterEnd = false;
  bool _loadingVoices = false;
  String? _voiceName;
  String? _voiceLocale;

  @override
  void initState() {
    super.initState();
    _displayTitle = widget.title;
    _chunks = splitOwnTtsChunks(widget.content);
    if (Platform.isAndroid) {
      _backgroundChannel.setMethodCallHandler(_onBackgroundAction);
    }
    unawaited(_initialize());
  }

  Future<void> _syncBackground({bool stop = false}) async {
    if (!Platform.isAndroid) return;
    try {
      if (stop) {
        await _backgroundChannel.invokeMethod('stop');
        return;
      }
      await _backgroundChannel.invokeMethod('update', {
        'title': '小宝噗听书',
        'episode': _displayTitle,
        'playing': _playing,
        'hasPrev': _index > 0,
        'hasNext': _index + 1 < _chunks.length || widget.onLoadNext != null,
      });
    } catch (_) {
      // 通知权限/前台服务不可用时不影响前台朗读。
    }
  }

  Future<void> _onBackgroundAction(MethodCall call) async {
    if (call.method != 'action' || !mounted) return;
    final action = call.arguments as String?;
    switch (action) {
      case 'play':
        if (!_playing) unawaited(_toggle());
      case 'pause':
        if (_playing) unawaited(_toggle());
      case 'prev':
        unawaited(_changeIndex(_index - 1));
      case 'next':
        unawaited(_changeIndex(_index + 1));
      case 'stop':
        unawaited(_stop());
    }
  }

  Future<void> _initialize() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final saved = prefs.getDouble(_ownTtsRateKey);
      if (saved != null && saved.isFinite) {
        _rate = saved.clamp(0.25, 1.0).toDouble();
      }
      _voiceName = prefs.getString('own_shell_tts_voice_name');
      _voiceLocale = prefs.getString('own_shell_tts_voice_locale');
      if (Platform.isIOS) {
        // iOS：共享音频会话并使用 playback 分类，配合 Info.plist UIBackgroundModes=audio，
        // 使锁屏/切后台时系统 TTS 仍可继续朗读（需真机验证）。
        await _tts.setSharedInstance(true);
        await _tts.setIosAudioCategory(
          IosTextToSpeechAudioCategory.playback,
          const [],
          IosTextToSpeechAudioMode.defaultMode,
        );
      }
      await _tts.setLanguage('zh-CN');
      await _tts.setSpeechRate(_rate);
      await _tts.setPitch(1.0);
      await _tts.setVolume(1.0);
      await _tts.awaitSpeakCompletion(true);
      if (_voiceName != null && _voiceName!.isNotEmpty) {
        try {
          await _tts.setVoice({
            'name': _voiceName!,
            'locale': _voiceLocale ?? 'zh-CN',
          });
        } catch (_) {
          // 已保存的音色可能已被系统移除，回退系统默认音色。
          _voiceName = null;
          _voiceLocale = null;
        }
      }
      if (!mounted) return;
      setState(() => _ready = true);
    } catch (error) {
      if (!mounted) return;
      setState(() => _error = '系统朗读初始化失败：$error');
    }
  }

  Future<void> _speakFrom(int index) async {
    if (!_ready || _chunks.isEmpty) return;
    final session = ++_session;
    final start = index.clamp(0, _chunks.length - 1);
    setState(() {
      _index = start;
      _playing = true;
      _error = null;
    });
    unawaited(_syncBackground());
    for (var i = start; i < _chunks.length; i++) {
      if (!mounted || session != _session || !_playing) return;
      setState(() {
        _index = i;
        _finishedAll = false;
      });
      unawaited(_syncBackground());
      try {
        await _tts.speak(_chunks[i]);
      } catch (error) {
        if (mounted && session == _session) {
          setState(() {
            _playing = false;
            _error = '朗读失败：$error';
          });
          unawaited(_syncBackground());
        }
        return;
      }
    }
    if (!mounted || session != _session || !_playing) return;
    if (_sleepAtChapterEnd) {
      // 定时「读完本章」：最后一段读完即停止，不加载下一章。
      await _stop();
      return;
    }
    final advance = decideOwnTtsAdvance(
      index: _index,
      chunkCount: _chunks.length,
      hasNextLoader: widget.onLoadNext != null,
    );
    if (advance == OwnTtsAdvance.loadNextChapter) {
      await _loadNextChapter(session);
    } else if (advance == OwnTtsAdvance.stop) {
      setState(() {
        _playing = false;
        _finishedAll = true;
      });
      unawaited(_syncBackground());
    }
  }

  Future<void> _loadNextChapter(int session) async {
    final loader = widget.onLoadNext;
    if (loader == null || _loadingNext) return;
    setState(() {
      _loadingNext = true;
      _error = null;
    });
    try {
      final next = await loader();
      if (!mounted || session != _session) return;
      if (next == null) {
        setState(() {
          _loadingNext = false;
          _playing = false;
          _finishedAll = true;
        });
        unawaited(_syncBackground());
        return;
      }
      final nextChunks = splitOwnTtsChunks(next.content);
      if (nextChunks.isEmpty) {
        setState(() {
          _loadingNext = false;
          _playing = false;
          _displayTitle = next.title;
          _chunks = const [];
        });
        unawaited(_syncBackground());
        return;
      }
      setState(() {
        _loadingNext = false;
        _displayTitle = next.title;
        _chunks = nextChunks;
        _index = 0;
      });
      await _speakFrom(0);
    } catch (error) {
      if (!mounted || session != _session) return;
      setState(() {
        _loadingNext = false;
        _playing = false;
        _error = '加载下一章失败：$error';
      });
      unawaited(_syncBackground());
    }
  }

  Future<void> _toggle() async {
    if (!_ready || _chunks.isEmpty) return;
    if (_playing) {
      _session++;
      setState(() => _playing = false);
      unawaited(_syncBackground());
      try {
        await _tts.stop();
      } catch (_) {}
    } else {
      if (_finishedAll) {
        setState(() {
          _finishedAll = false;
          _index = 0;
        });
      } else {
        setState(() => _finishedAll = false);
      }
      await _speakFrom(_index);
    }
  }

  Future<void> _stop() async {
    _session++;
    _clearSleepTimer();
    setState(() {
      _playing = false;
      _loadingNext = false;
      _finishedAll = false;
      _index = 0;
    });
    unawaited(_syncBackground(stop: true));
    try {
      await _tts.stop();
    } catch (_) {}
  }

  void _clearSleepTimer() {
    _sleepTimer?.cancel();
    _sleepTimer = null;
    _sleepDeadline = null;
    _sleepAtChapterEnd = false;
  }

  void _setSleepTimer({Duration? duration, bool atChapterEnd = false}) {
    _sleepTimer?.cancel();
    _sleepTimer = null;
    _sleepDeadline = null;
    _sleepAtChapterEnd = atChapterEnd;
    if (duration != null) {
      _sleepDeadline = DateTime.now().add(duration);
      _sleepTimer = Timer(duration, () {
        _sleepTimer = null;
        _sleepDeadline = null;
        _sleepAtChapterEnd = false;
        if (mounted) unawaited(_stop());
      });
    }
    if (mounted) setState(() {});
  }

  Future<void> _showSleepTimer() async {
    await showModalBottomSheet<void>(
      context: context,
      builder: (sheetContext) {
        return SafeArea(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Padding(
                padding: EdgeInsets.all(14),
                child: Text('定时关闭'),
              ),
              ListTile(
                title: const Text('不开启'),
                onTap: () {
                  Navigator.of(sheetContext).pop();
                  _setSleepTimer();
                },
              ),
              ListTile(
                title: const Text('15 分钟后停止'),
                onTap: () {
                  Navigator.of(sheetContext).pop();
                  _setSleepTimer(duration: const Duration(minutes: 15));
                },
              ),
              ListTile(
                title: const Text('30 分钟后停止'),
                onTap: () {
                  Navigator.of(sheetContext).pop();
                  _setSleepTimer(duration: const Duration(minutes: 30));
                },
              ),
              ListTile(
                title: const Text('60 分钟后停止'),
                onTap: () {
                  Navigator.of(sheetContext).pop();
                  _setSleepTimer(duration: const Duration(minutes: 60));
                },
              ),
              ListTile(
                title: const Text('读完本章后停止'),
                onTap: () {
                  Navigator.of(sheetContext).pop();
                  _setSleepTimer(atChapterEnd: true);
                },
              ),
            ],
          ),
        );
      },
    );
  }

  Future<void> _saveVoiceChoice() async {
    final prefs = await SharedPreferences.getInstance();
    if (_voiceName == null || _voiceName!.isEmpty) {
      await prefs.remove('own_shell_tts_voice_name');
      await prefs.remove('own_shell_tts_voice_locale');
    } else {
      await prefs.setString('own_shell_tts_voice_name', _voiceName!);
      await prefs.setString('own_shell_tts_voice_locale', _voiceLocale ?? '');
    }
  }

  Future<void> _applyVoiceChoice() async {
    final wasPlaying = _playing;
    if (_playing) {
      _session++;
      setState(() => _playing = false);
      try {
        await _tts.stop();
      } catch (_) {}
    }
    try {
      if (_voiceName == null || _voiceName!.isEmpty) {
        await _tts.setLanguage('zh-CN');
      } else {
        await _tts.setVoice({
          'name': _voiceName!,
          'locale': _voiceLocale ?? 'zh-CN',
        });
      }
      await _tts.setSpeechRate(_rate);
      if (wasPlaying && mounted) {
        await _speakFrom(_index);
      }
    } catch (error) {
      if (!mounted) return;
      setState(() => _error = '切换音色失败：$error');
    }
  }

  Future<void> _showVoiceSettings() async {
    if (_loadingVoices) return;
    setState(() => _loadingVoices = true);
    var voices = const <Map<String, String>>[];
    try {
      final raw = await _tts.getVoices;
      if (raw is List) {
        final seen = <String>{};
        voices = [
          for (final item in raw)
            if (item is Map &&
                (item['name']?.toString() ?? '').isNotEmpty &&
                seen.add(
                  '${item['name']}|${item['locale'] ?? ''}',
                ))
              {
                'name': item['name'].toString(),
                'locale': item['locale']?.toString() ?? '',
              },
        ];
        voices.sort((a, b) {
          final aZh = (a['locale'] ?? '').toLowerCase().startsWith('zh');
          final bZh = (b['locale'] ?? '').toLowerCase().startsWith('zh');
          if (aZh != bZh) return aZh ? -1 : 1;
          final byLocale = (a['locale'] ?? '').compareTo(b['locale'] ?? '');
          return byLocale != 0
              ? byLocale
              : (a['name'] ?? '').compareTo(b['name'] ?? '');
        });
      }
    } catch (_) {
      voices = const [];
    }
    if (!mounted) return;
    setState(() => _loadingVoices = false);
    if (voices.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('系统没有返回可用音色列表；请先在系统设置安装语音包')),
      );
      return;
    }
    await showModalBottomSheet<void>(
      context: context,
      builder: (sheetContext) {
        return SizedBox(
          height: 440,
          child: SafeArea(
            child: Column(
              children: [
                Padding(
                  padding: const EdgeInsets.all(14),
                  child: Text(
                    '音色与语言（${voices.length}）',
                    style: Theme.of(context).textTheme.titleMedium,
                  ),
                ),
                Expanded(
                  child: ListView.separated(
                    itemCount: voices.length + 1,
                    separatorBuilder: (_, _) => const Divider(height: 1),
                    itemBuilder: (context, index) {
                      if (index == 0) {
                        final selected = _voiceName == null;
                        return ListTile(
                          leading: Icon(
                            selected
                                ? Icons.radio_button_checked
                                : Icons.radio_button_off,
                          ),
                          title: const Text('系统默认（中文）'),
                          onTap: () async {
                            Navigator.of(sheetContext).pop();
                            _voiceName = null;
                            _voiceLocale = null;
                            await _saveVoiceChoice();
                            await _applyVoiceChoice();
                          },
                        );
                      }
                      final voice = voices[index - 1];
                      final name = voice['name'] ?? '';
                      final locale = voice['locale'] ?? '';
                      final selected = _voiceName == name && _voiceLocale == locale;
                      return ListTile(
                        leading: Icon(
                          selected
                              ? Icons.radio_button_checked
                              : Icons.radio_button_off,
                        ),
                        title: Text(name),
                        subtitle: Text(locale.isEmpty ? '未知语言' : locale),
                        onTap: () async {
                          Navigator.of(sheetContext).pop();
                          _voiceName = name;
                          _voiceLocale = locale;
                          await _saveVoiceChoice();
                          await _applyVoiceChoice();
                        },
                      );
                    },
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  Future<void> _changeIndex(int index) async {
    final target = index.clamp(0, _chunks.length - 1);
    if (_playing) {
      _session++;
      try {
        await _tts.stop();
      } catch (_) {}
      await _speakFrom(target);
    } else if (mounted) {
      setState(() {
        _index = target;
        _finishedAll = false;
      });
      unawaited(_syncBackground());
    }
  }

  Future<void> _setRate(double value) async {
    final next = value.clamp(0.25, 1.0).toDouble();
    setState(() => _rate = next);
    try {
      await _tts.setSpeechRate(next);
      final prefs = await SharedPreferences.getInstance();
      await prefs.setDouble(_ownTtsRateKey, next);
    } catch (_) {}
  }

  @override
  void dispose() {
    _clearSleepTimer();
    _session++;
    if (Platform.isAndroid) {
      _backgroundChannel.setMethodCallHandler(null);
      unawaited(_syncBackground(stop: true));
    }
    unawaited(_tts.stop().catchError((Object _) {}));
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Scaffold(
      appBar: AppBar(
        title: Text('听书 · $_displayTitle'),
        actions: [
          IconButton(
            key: const ValueKey('own-shell-tts-voice'),
            tooltip: '音色与语言',
            onPressed: _loadingVoices ? null : _showVoiceSettings,
            icon: const Icon(Icons.record_voice_over_outlined),
          ),
          IconButton(
            key: const ValueKey('own-shell-tts-sleep'),
            tooltip: '定时关闭',
            onPressed: _showSleepTimer,
            icon: const Icon(Icons.bedtime_outlined),
          ),
        ],
      ),
      body: Column(
        children: [
          if (!_ready && _error == null)
            const Expanded(child: Center(child: CircularProgressIndicator()))
          else if (_chunks.isEmpty)
            const Expanded(child: Center(child: Text('没有可朗读的正文')))
          else
            Expanded(
              child: ListView.builder(
                padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
                itemCount: _chunks.length,
                itemBuilder: (context, index) {
                  final selected = index == _index;
                  return InkWell(
                    onTap: () => _changeIndex(index),
                    borderRadius: BorderRadius.circular(10),
                    child: Container(
                      margin: const EdgeInsets.only(bottom: 8),
                      padding: const EdgeInsets.all(12),
                      decoration: BoxDecoration(
                        color: selected
                            ? theme.colorScheme.primaryContainer
                            : Colors.transparent,
                        borderRadius: BorderRadius.circular(10),
                      ),
                      child: Text(
                        _chunks[index],
                        style: theme.textTheme.bodyLarge?.copyWith(
                          height: 1.7,
                          fontWeight:
                              selected ? FontWeight.w600 : FontWeight.w400,
                        ),
                      ),
                    ),
                  );
                },
              ),
            ),
          if (_error != null)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
              child: Text(
                _error!,
                style: TextStyle(color: theme.colorScheme.error),
                textAlign: TextAlign.center,
              ),
            ),
          SafeArea(
            top: false,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(12, 4, 12, 10),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    _loadingNext
                        ? '正在加载下一章…'
                        : _chunks.isEmpty
                        ? ''
                        : _playing
                        ? '正在朗读 ${_index + 1}/${_chunks.length}'
                        : _finishedAll
                        ? '已读完最后一章'
                        : '已暂停 · 第 ${_index + 1}/${_chunks.length} 段',
                    style: theme.textTheme.bodySmall,
                  ),
                  if (_sleepAtChapterEnd || _sleepDeadline != null)
                    Text(
                      _sleepAtChapterEnd
                          ? '定时关闭：读完本章后停止'
                          : '定时关闭：${_sleepDeadline!.difference(DateTime.now()).inMinutes.clamp(0, 999)} 分钟后停止',
                      style: theme.textTheme.bodySmall,
                    ),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      IconButton(
                        tooltip: '上一段',
                        onPressed: !_ready || _chunks.isEmpty
                            ? null
                            : () => _changeIndex(_index - 1),
                        icon: const Icon(Icons.skip_previous),
                      ),
                      IconButton.filled(
                        key: const ValueKey('own-shell-tts-toggle'),
                        tooltip: _playing ? '暂停' : '播放',
                        onPressed: !_ready || _chunks.isEmpty ? null : _toggle,
                        iconSize: 32,
                        icon: Icon(
                          _playing
                              ? Icons.pause_rounded
                              : Icons.play_arrow_rounded,
                        ),
                      ),
                      IconButton(
                        tooltip: '下一段',
                        onPressed: !_ready || _chunks.isEmpty
                            ? null
                            : () => _changeIndex(_index + 1),
                        icon: const Icon(Icons.skip_next),
                      ),
                      IconButton(
                        tooltip: '停止',
                        onPressed: _playing ? _stop : null,
                        icon: const Icon(Icons.stop_circle_outlined),
                      ),
                    ],
                  ),
                  Row(
                    children: [
                      Text('语速 ${(_rate / 0.5).toStringAsFixed(2)}x'),
                      Expanded(
                        child: Slider(
                          value: _rate,
                          min: 0.25,
                          max: 1.0,
                          divisions: 15,
                          label: '${(_rate / 0.5).toStringAsFixed(2)}x',
                          onChanged: _setRate,
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}
