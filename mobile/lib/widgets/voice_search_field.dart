import 'package:flutter/material.dart';
import 'package:speech_to_text/speech_to_text.dart';

/// Reusable mic + optional clear suffix icon widget for any search TextField.
/// Uses Hindi (`hi_IN`) speech recognition with live partial results.
class VoiceMicSuffix extends StatefulWidget {
  const VoiceMicSuffix({
    super.key,
    required this.controller,
    this.onChanged,
    this.onClear,
    this.showClear = true,
    this.accentColor = const Color(0xff1E40AF),
  });

  final TextEditingController controller;
  final ValueChanged<String>? onChanged;
  final VoidCallback? onClear;
  final bool showClear;
  final Color accentColor;

  @override
  State<VoiceMicSuffix> createState() => _VoiceMicSuffixState();
}

class _VoiceMicSuffixState extends State<VoiceMicSuffix> {
  final SpeechToText _speech = SpeechToText();
  bool _available = false;
  bool _listening = false;
  bool _initTried = false;

  @override
  void initState() {
    super.initState();
    widget.controller.addListener(_onTextChanged);
  }

  void _onTextChanged() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    widget.controller.removeListener(_onTextChanged);
    if (_listening) {
      _speech.stop();
    }
    super.dispose();
  }

  Future<bool> _ensureInitialized() async {
    if (_available) return true;
    if (!_initTried) {
      _initTried = true;
      try {
        _available = await _speech.initialize(
          onStatus: (status) {
            if (!mounted) return;
            final active = status == 'listening';
            if (_listening != active) {
              setState(() => _listening = active);
            }
          },
          onError: (_) {
            if (!mounted) return;
            if (_listening) setState(() => _listening = false);
          },
        );
      } catch (_) {
        _available = false;
      }
    }
    return _available;
  }

  Future<void> _toggleListening() async {
    if (_listening) {
      await _speech.stop();
      if (mounted) setState(() => _listening = false);
      return;
    }

    final ok = await _ensureInitialized();
    if (!ok) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('इस डिवाइस पर वॉइस सर्च (माइक) उपलब्ध नहीं है'),
            behavior: SnackBarBehavior.floating,
            duration: Duration(seconds: 2),
          ),
        );
      }
      return;
    }

    if (mounted) setState(() => _listening = true);
    await _speech.listen(
      listenOptions: SpeechListenOptions(
        localeId: 'hi_IN',
        listenMode: ListenMode.search,
        partialResults: true,
        cancelOnError: true,
      ),
      onResult: (result) {
        final spoken = result.recognizedWords.trim();
        if (spoken.isEmpty) return;
        widget.controller.text = spoken;
        widget.controller.selection = TextSelection.fromPosition(
          TextPosition(offset: spoken.length),
        );
        widget.onChanged?.call(spoken);
        if (result.finalResult && mounted) {
          setState(() => _listening = false);
        }
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final hasText = widget.controller.text.trim().isNotEmpty;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (widget.showClear && hasText)
          IconButton(
            tooltip: 'साफ़ करें',
            visualDensity: VisualDensity.compact,
            icon: const Icon(Icons.close_rounded, size: 18, color: Color(0xff64748B)),
            onPressed: () {
              widget.controller.clear();
              widget.onClear?.call();
              widget.onChanged?.call('');
            },
          ),
        IconButton(
          tooltip: _listening ? 'सुनना बंद करें' : 'बोलकर खोजें',
          visualDensity: VisualDensity.compact,
          onPressed: _toggleListening,
          icon: AnimatedContainer(
            duration: const Duration(milliseconds: 180),
            padding: const EdgeInsets.all(6),
            decoration: BoxDecoration(
              color: _listening ? const Color(0xffFEE2E2) : widget.accentColor.withValues(alpha: 0.10),
              shape: BoxShape.circle,
            ),
            child: Icon(
              _listening ? Icons.mic_rounded : Icons.mic_none_rounded,
              size: 18,
              color: _listening ? const Color(0xffDC2626) : widget.accentColor,
            ),
          ),
        ),
      ],
    );
  }
}
