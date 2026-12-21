import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../services/native_player.dart';
import '../services/system_tts.dart';

const String _ownListenRateKey = 'own_listen_rate';

/// 听书自动连播的下一章内容。
class OwnTtsChapter {
  const OwnTtsChapter({required this.title, required this.content});

  final String title;
  final String content;
}

enum OwnTtsAdvance { nextChunk, loadNextChapter, stop }

/// 决定当前段朗读完成后下一步做什么（纯逻辑，便于单测）。
OwnTtsAdvance decideOwnTtsAdvance({
  required int index,
  required int chunkCount,
  required bool hasNextLoader,
}) {
  if (index + 1 < chunkCount) return OwnTtsAdvance.nextChunk;
  if (hasNextLoader) return OwnTtsAdvance.loadNextChapter;
  return OwnTtsAdvance.stop;
}

/// 把章节正文切成适合系统 TTS 朗读的短段（优先按换行/标点切，每段不超过
/// [maxChars] 个字符），返回顺序保持不变。
List<String> splitOwnTtsChunks(String content, {int maxChars = 120}) {
  final chunks = <String>[];
  for (final rawLine in content.split('\n')) {
    final line = rawLine.trim();
    if (line.isEmpty) continue;
    if (line.length <= maxChars) {
      chunks.add(line);
      continue;
    }
    final buffer = StringBuffer();
    for (final rune in line.runes) {
      final char = String.fromCharCode(rune);
      buffer.write(char);
      final isPunctuation = '。！？!?；;，,'.contains(char);
      if (buffer.length >= maxChars || (isPunctuation && buffer.length >= 30)) {
        chunks.add(buffer.toString());
        buffer.clear();
      }
    }
    final rest = buffer.toString().trim();
    if (rest.isNotEmpty) chunks.add(rest);
  }
  return chunks;
}

/// 小宝核心听书 MVP：用系统 TTS 朗读本地书/书源章节，支持分段与语速调节。
class OwnCoreListenPage extends StatefulWidget {
  const OwnCoreListenPage({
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
  State<OwnCoreListenPage> createState() => _OwnCoreListenPageState();
}

class _OwnCoreListenPageState extends State<OwnCoreListenPage> {
  late List<String> _chunks;
  int _index = 0;
  bool _playing = false;
  bool _loading = true;
  String? _error;
  double _rate = 1.0;
  String? _currentId;
  int _utteranceSeq = 0;
  StreamSubscription<dynamic>? _ttsSubscription;
  late String _displayTitle;
  bool _loadingNext = false;
  bool _finishedAll = false;
  late String _mediaOwner;
  Timer? _sleepTimer;
  DateTime? _sleepDeadline;
  bool _sleepAtChapterEnd = false;
  String? _engine;
  String? _voice;
  List<SystemTtsEngine> _engines = const [];
  List<SystemTtsVoice> _voices = const [];

  @override
  void initState() {
    super.initState();
    _displayTitle = widget.title;
    _mediaOwner = 'own-core-tts-${identityHashCode(this)}';
    _chunks = splitOwnTtsChunks(widget.content);
    NativePlayer.setRemoteCommandHandler(
      owner: _mediaOwner,
      onAction: _handleRemoteAction,
      onBecomingNoisy: _handleBecomingNoisy,
    );
    _ttsSubscription = SystemTts.events.listen(
      _onTtsEvent,
      onError: (Object error) {
        if (!mounted) return;
        setState(() {
          _playing = false;
          _error = SystemTts.errorMessage(error);
        });
      },
    );
    unawaited(_initialize());
  }

  void _handleRemoteAction(String action) {
    if (!mounted) return;
    switch (action) {
      case 'play':
        if (!_playing) unawaited(_toggle());
      case 'pause':
        if (_playing) unawaited(_toggle());
      case 'playPause':
        unawaited(_toggle());
      case 'prev':
        unawaited(_changeIndex(_index - 1));
      case 'next':
        unawaited(_changeIndex(_index + 1));
      case 'stop':
        unawaited(_stop());
    }
  }

  void _handleBecomingNoisy() {
    unawaited(_stop());
  }

  void _syncForeground() {
    final charsPerSecond = 4.0 * _rate;
    final totalChars = _chunks.fold<int>(0, (sum, chunk) => sum + chunk.length);
    final before = _chunks
        .take(_index)
        .fold<int>(0, (sum, chunk) => sum + chunk.length);
    unawaited(
      NativePlayer.startListenForeground(
        owner: _mediaOwner,
        title: '小宝听书',
        episode: _displayTitle,
        chapterId: _displayTitle,
        playing: _playing,
        hasPrev: _index > 0,
        hasNext: _index + 1 < _chunks.length || widget.onLoadNext != null,
        positionMs: charsPerSecond <= 0
            ? 0
            : (before / charsPerSecond * 1000).round(),
        durationMs: charsPerSecond <= 0
            ? 0
            : (totalChars / charsPerSecond * 1000).round(),
        speed: _rate,
      ),
    );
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

  void _clearSleepTimer() {
    _sleepTimer?.cancel();
    _sleepTimer = null;
    _sleepDeadline = null;
    _sleepAtChapterEnd = false;
  }

  Future<void> _saveTtsChoice() async {
    final prefs = await SharedPreferences.getInstance();
    if (_engine == null || _engine!.isEmpty) {
      await prefs.remove('own_listen_engine');
    } else {
      await prefs.setString('own_listen_engine', _engine!);
    }
    if (_voice == null || _voice!.isEmpty) {
      await prefs.remove('own_listen_voice');
    } else {
      await prefs.setString('own_listen_voice', _voice!);
    }
  }

  Future<void> _applyTtsChoice() async {
    final wasPlaying = _playing;
    if (_playing) {
      try {
        await SystemTts.stop();
      } catch (_) {}
      _currentId = null;
    }
    try {
      await SystemTts.initialize(
        SystemTtsPreferences(engine: _engine, voice: _voice, rate: _rate),
      );
      await SystemTts.setRate(_rate);
      if (wasPlaying && mounted) {
        await _speakIndex(_index);
      }
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _playing = false;
        _error = SystemTts.errorMessage(error);
      });
    }
  }

  Future<void> _showVoiceSettings() async {
    setState(() => _loading = true);
    try {
      final result = await SystemTts.engines();
      _engines = result.engines;
      _voices = await SystemTts.voices(engine: _engine ?? result.defaultEngine);
    } catch (error) {
      _engines = const [];
      _voices = const [];
    }
    if (!mounted) return;
    setState(() => _loading = false);
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      builder: (sheetContext) {
        return StatefulBuilder(
          builder: (context, setSheetState) {
            final theme = Theme.of(context);
            return SafeArea(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(20, 16, 20, 24),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('音色与引擎', style: theme.textTheme.titleMedium),
                    const SizedBox(height: 12),
                    const Text('朗读引擎'),
                    const SizedBox(height: 4),
                    DropdownButton<String>(
                      value: _engines.any((e) => e.package == _engine)
                          ? _engine
                          : '',
                      isExpanded: true,
                      items: [
                        const DropdownMenuItem(value: '', child: Text('系统默认')),
                        for (final engine in _engines)
                          DropdownMenuItem(
                            value: engine.package,
                            child: Text(
                              engine.label,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                      ],
                      onChanged: (value) async {
                        _engine = (value == null || value.isEmpty) ? null : value;
                        await _saveTtsChoice();
                        _voices = await SystemTts.voices(engine: _engine);
                        await _applyTtsChoice();
                        if (mounted) {
                          setState(() {});
                          setSheetState(() {});
                        }
                      },
                    ),
                    const SizedBox(height: 10),
                    const Text('音色'),
                    const SizedBox(height: 4),
                    DropdownButton<String>(
                      value: _voices.any((v) => v.name == _voice)
                          ? _voice
                          : '',
                      isExpanded: true,
                      items: [
                        const DropdownMenuItem(value: '', child: Text('系统默认')),
                        for (final voice in _voices)
                          DropdownMenuItem(
                            value: voice.name,
                            child: Text(
                              voice.label,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                      ],
                      onChanged: (value) async {
                        _voice = (value == null || value.isEmpty) ? null : value;
                        await _saveTtsChoice();
                        await _applyTtsChoice();
                        if (mounted) {
                          setState(() {});
                          setSheetState(() {});
                        }
                      },
                    ),
                    const SizedBox(height: 10),
                    Text(
                      '音色列表来自系统 TTS；若没有想要的中文音色，请先在系统设置中安装对应语音包。',
                      style: theme.textTheme.bodySmall,
                    ),
                  ],
                ),
              ),
            );
          },
        );
      },
    );
  }

  Future<void> _showSleepTimerSheet() async {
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

  Future<void> _initialize() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final savedRate = prefs.getDouble(_ownListenRateKey);
      if (savedRate != null && savedRate.isFinite) {
        _rate = savedRate.clamp(0.5, 2.0).toDouble();
      }
      final ttsPrefs = await SystemTtsPreferences.load();
      _engine = prefs.getString('own_listen_engine') ?? ttsPrefs.engine;
      _voice = prefs.getString('own_listen_voice') ?? ttsPrefs.voice;
      await SystemTts.initialize(
        SystemTtsPreferences(engine: _engine, voice: _voice, rate: _rate),
      );
      await SystemTts.setRate(_rate);
      if (!mounted) return;
      setState(() => _loading = false);
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = SystemTts.errorMessage(error);
      });
    }
  }

  void _onTtsEvent(dynamic event) {
    if (!mounted || event is! Map) return;
    final id = event['id'];
    if (id is! String || id != _currentId) return;
    final type = event['type'];
    if (type == 'done') {
      _currentId = null;
      if (!_playing) return;
      final advance = decideOwnTtsAdvance(
        index: _index,
        chunkCount: _chunks.length,
        hasNextLoader: widget.onLoadNext != null,
      );
      if (advance == OwnTtsAdvance.nextChunk) {
        unawaited(_speakIndex(_index + 1));
      } else if (_sleepAtChapterEnd) {
        // 定时关闭选的是「读完本章」：最后一段读完就停止，不加载下一章。
        unawaited(_stop());
      } else if (advance == OwnTtsAdvance.loadNextChapter) {
        unawaited(_loadNextChapter());
      } else {
        setState(() {
          _playing = false;
          _finishedAll = true;
        });
        _syncForeground();
      }
    } else if (type == 'error') {
      _currentId = null;
      setState(() {
        _playing = false;
        _error = '系统朗读出错，请检查系统语音引擎设置';
      });
      unawaited(NativePlayer.stopListenForeground(owner: _mediaOwner));
    }
  }

  Future<void> _speakIndex(int index) async {
    if (_loading || _chunks.isEmpty || index < 0 || index >= _chunks.length) {
      return;
    }
    final id = 'own-tts-${DateTime.now().microsecondsSinceEpoch}-${_utteranceSeq++}';
    _currentId = id;
    setState(() {
      _index = index;
      _playing = true;
      _error = null;
      _finishedAll = false;
    });
    _syncForeground();
    try {
      await SystemTts.speak(_chunks[index], id);
    } catch (error) {
      if (!mounted) return;
      _currentId = null;
      setState(() {
        _playing = false;
        _error = SystemTts.errorMessage(error);
      });
      unawaited(NativePlayer.stopListenForeground(owner: _mediaOwner));
    }
  }

  Future<void> _loadNextChapter() async {
    final loader = widget.onLoadNext;
    if (loader == null || _loadingNext) return;
    setState(() {
      _loadingNext = true;
      _error = null;
    });
    try {
      final next = await loader();
      if (!mounted) return;
      if (next == null) {
        setState(() {
          _loadingNext = false;
          _playing = false;
          _finishedAll = true;
        });
        _syncForeground();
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
        return;
      }
      setState(() {
        _loadingNext = false;
        _displayTitle = next.title;
        _chunks = nextChunks;
        _index = 0;
      });
      await _speakIndex(0);
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _loadingNext = false;
        _playing = false;
        _error = '加载下一章失败：$error';
      });
    }
  }

  Future<void> _toggle() async {
    if (_loading || _chunks.isEmpty) return;
    if (_playing) {
      try {
        await SystemTts.pause();
      } catch (_) {}
      if (!mounted) return;
      _currentId = null;
      setState(() => _playing = false);
      _syncForeground();
    } else {
      if (_finishedAll) {
        setState(() {
          _finishedAll = false;
          _index = 0;
        });
      }
      await _speakIndex(_index);
    }
  }

  Future<void> _stop() async {
    _currentId = null;
    _clearSleepTimer();
    try {
      await SystemTts.stop();
    } catch (_) {}
    unawaited(NativePlayer.stopListenForeground(owner: _mediaOwner));
    if (!mounted) return;
    setState(() => _playing = false);
  }

  Future<void> _changeIndex(int nextIndex) async {
    if (_chunks.isEmpty) return;
    final clamped = nextIndex.clamp(0, _chunks.length - 1);
    if (_playing) {
      _currentId = null;
      try {
        await SystemTts.stop();
      } catch (_) {}
    }
    await _speakIndex(clamped);
  }

  Future<void> _setRate(double value) async {
    final next = value.clamp(0.5, 2.0).toDouble();
    setState(() => _rate = next);
    _syncForeground();
    try {
      await SystemTts.setRate(next);
      final prefs = await SharedPreferences.getInstance();
      await prefs.setDouble(_ownListenRateKey, next);
    } catch (_) {}
  }

  @override
  void dispose() {
    _clearSleepTimer();
    unawaited(_ttsSubscription?.cancel());
    _currentId = null;
    unawaited(SystemTts.stop().catchError((Object _) {}));
    NativePlayer.clearRemoteCommandHandler(owner: _mediaOwner);
    unawaited(NativePlayer.stopListenForeground(owner: _mediaOwner));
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
            key: const ValueKey('own-tts-voices'),
            tooltip: '音色与引擎',
            onPressed: _showVoiceSettings,
            icon: const Icon(Icons.record_voice_over_outlined),
          ),
          IconButton(
            key: const ValueKey('own-tts-sleep'),
            tooltip: '定时关闭',
            onPressed: _showSleepTimerSheet,
            icon: const Icon(Icons.bedtime_outlined),
          ),
        ],
      ),
      body: Column(
        children: [
          if (_loading)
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
                          fontWeight: selected ? FontWeight.w600 : FontWeight.w400,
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
                        onPressed: _loading || _chunks.isEmpty
                            ? null
                            : () => _changeIndex(_index - 1),
                        icon: const Icon(Icons.skip_previous),
                      ),
                      IconButton.filled(
                        key: const ValueKey('own-tts-toggle'),
                        tooltip: _playing ? '暂停' : '播放',
                        onPressed: _loading || _chunks.isEmpty ? null : _toggle,
                        iconSize: 32,
                        icon: Icon(
                          _playing
                              ? Icons.pause_rounded
                              : Icons.play_arrow_rounded,
                        ),
                      ),
                      IconButton(
                        tooltip: '下一段',
                        onPressed: _loading || _chunks.isEmpty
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
                      Text('语速 ${_rate.toStringAsFixed(2)}x'),
                      Expanded(
                        child: Slider(
                          value: _rate,
                          min: 0.5,
                          max: 2.0,
                          divisions: 15,
                          label: '${_rate.toStringAsFixed(2)}x',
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
