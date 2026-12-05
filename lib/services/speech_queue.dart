/// Lifecycle state of the routine speech queue.
enum SpeechState { idle, speaking, queued }

class _SpeechItem {
  const _SpeechItem(this.text, this.key, this.priority, this.expiresAt, this.onSpoken);
  final void Function()? onSpoken;
  final String text, key;
  final int priority;
  final DateTime? expiresAt;
  bool expired(DateTime now) => expiresAt != null && !now.isBefore(expiresAt!);
}

/// Bounded, priority-ordered routine queue. Critical emergency interruption is
/// owned by VoiceService; ordinary utterances finish before the next starts.
class SpeechQueue {
  SpeechQueue({DateTime Function()? clock, this.maxPending = 16})
    : _clock = clock ?? DateTime.now;
  final DateTime Function() _clock;
  final int maxPending;
  final List<_SpeechItem> _pending = [];
  _SpeechItem? _active;
  bool _speaking = false;
  void _expire() => _pending.removeWhere((item) => item.expired(_clock()));
  SpeechState get state {
    _expire();
    if (_speaking) return SpeechState.speaking;
    return _pending.isNotEmpty ? SpeechState.queued : SpeechState.idle;
  }

  bool get isSpeaking => _speaking;
  bool get hasPending {
    _expire();
    return _pending.isNotEmpty;
  }

  int get pendingCount {
    _expire();
    return _pending.length;
  }

  void Function()? get onActiveSpoken => _active?.onSpoken;
  String? get activeSentence => _active?.text;
  bool get activeExpired => _active?.expired(_clock()) ?? false;
  List<String> get pending {
    _expire();
    return List.unmodifiable(_pending.map((item) => item.text));
  }

  /// Semantic keys deduplicate equivalent wordings. Higher priorities go first;
  /// equal-priority items retain FIFO order. Expired messages are never started.
  bool add(
    String sentence, {
    String? semanticKey,
    int priority = 0,
    DateTime? expiresAt,
    void Function()? onSpoken,
  }) {
    _expire();
    final text = sentence.trim(), key = semanticKey ?? sentence.trim();
    if (text.isEmpty ||
        key.isEmpty ||
        (expiresAt != null && !_clock().isBefore(expiresAt)))
      return false;
    if (_pending.any((item) => item.key == key) ||
        (_speaking && _active?.key == key))
      return false;
    if (_pending.length >= maxPending) {
      if (_pending.isEmpty || _pending.last.priority >= priority) return false;
      _pending.removeLast();
    }
    final item = _SpeechItem(text, key, priority, expiresAt, onSpoken);
    final index = _pending.indexWhere(
      (existing) => existing.priority < priority,
    );
    if (index < 0) {
      _pending.add(item);
    } else {
      _pending.insert(index, item);
    }
    return true;
  }

  String? takeNext() {
    _expire();
    if (_pending.isEmpty) return null;
    _active = _pending.removeAt(0);
    _speaking = true;
    return _active!.text;
  }

  void finishCurrent() {
    _active = null;
    _speaking = false;
  }

  void clear() {
    _pending.clear();
    _active = null;
    _speaking = false;
  }

  void removePending(String key) => _pending.removeWhere((item) => item.key == key);

  void clearPending() => _pending.clear();
}
