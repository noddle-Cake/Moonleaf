import 'package:flutter/cupertino.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

import '../ui/components.dart';
import '../ui/tokens.dart';
import 'dictionary.dart';
import 'word_list.dart';

/// A short definition shown above the edit menu when a word is held, like
/// the dictionary card on a Kindle. Tapping it opens the full definition.
class DefinitionPreview extends StatelessWidget {
  const DefinitionPreview({
    super.key,
    required this.word,
    required this.language,
    required this.color,
    required this.onOpen,
    this.onSpeak,
    this.dictionary,
    this.book,
  });
  final String word, language;
  final Color color;
  final VoidCallback onOpen;

  /// The book the word is in, kept with it in My Words.
  final String? book;

  /// Reads the word and its definition aloud.
  final Future<void> Function(String text)? onSpeak;
  final Dictionary? dictionary;

  @override
  Widget build(BuildContext context) {
    final muted = color.withValues(alpha: .65);
    return FutureBuilder<Definition?>(
      // Keyed by word so a new selection looks up again.
      key: ValueKey('$language:$word'),
      future: (dictionary ?? Dictionary.instance).define(
        word,
        language: language,
      ),
      builder: (context, snap) {
        final definition = snap.data;
        final meaning = definition?.meanings.first;
        final String body;
        if (snap.connectionState != ConnectionState.done) {
          body = 'Looking up…';
        } else if (meaning == null) {
          body = 'No definition found. Tap to search Wiktionary.';
        } else {
          body = meaning.senses.first.definition;
        }
        return Semantics(
          button: true,
          label: 'Definition of $word',
          child: InkWell(
            key: const Key('definition-preview'),
            onTap: onOpen,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(14, 10, 14, 10),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: Text.rich(
                          TextSpan(
                            children: [
                              TextSpan(
                                text: meaning?.lemma ?? word,
                                style: const TextStyle(
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                              if (meaning != null)
                                TextSpan(
                                  text: '  ${meaning.partOfSpeech}',
                                  style: TextStyle(
                                    color: muted,
                                    fontStyle: FontStyle.italic,
                                  ),
                                ),
                            ],
                          ),
                          style: TextStyles.subheadline.copyWith(color: color),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                      if (definition != null)
                        SizedBox(
                          width: 32,
                          height: 24,
                          child: SaveWordButton(
                            key: const Key('definition-save'),
                            word: meaning?.lemma ?? word,
                            language: language,
                            book: book,
                            color: color,
                            size: 18,
                          ),
                        ),
                      if (onSpeak != null && definition != null)
                        SizedBox(
                          width: 32,
                          height: 24,
                          child: IconButton(
                            key: const Key('definition-speak'),
                            tooltip: 'Read aloud',
                            padding: EdgeInsets.zero,
                            iconSize: 18,
                            color: color,
                            icon: const Icon(CupertinoIcons.speaker_2),
                            onPressed: () =>
                                onSpeak!(spokenDefinition(definition)),
                          ),
                        ),
                    ],
                  ),
                  const SizedBox(height: 3),
                  Text(
                    body,
                    style: TextStyles.footnote.copyWith(color: color),
                    maxLines: 3,
                    overflow: TextOverflow.ellipsis,
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}

/// Shows everything the dictionary has for [text] in a sheet.
Future<void> showDefinition(
  BuildContext context,
  String text, {
  String language = 'en',
  Dictionary? dictionary,
  Future<void> Function(String text)? onSpeak,
  String? book,
}) => showAppleSheet<void>(
  context: context,
  medium: true,
  builder: (context, scroll) => DefinitionSheet(
    text: text,
    language: language,
    scroll: scroll,
    dictionary: dictionary,
    onSpeak: onSpeak,
    book: book,
  ),
);

/// What's read aloud for a definition: the word, then the first meaning of
/// up to [meanings] parts of speech.
String spokenDefinition(Definition d, {int meanings = 1}) {
  final parts = [d.word];
  for (final m in d.meanings.take(meanings)) {
    final lead = meanings > 1 && m.partOfSpeech.isNotEmpty
        ? '${m.partOfSpeech}: '
        : '';
    parts.add('$lead${m.senses.first.definition}');
  }
  return parts
      .map((p) => p.trim())
      .map((p) => RegExp(r'[.!?]$').hasMatch(p) ? p : '$p.')
      .join(' ');
}

/// The full definition of [text]. Tapping a word in a definition looks it
/// up in the same sheet; the back button returns to the word before.
class DefinitionSheet extends StatefulWidget {
  const DefinitionSheet({
    super.key,
    required this.text,
    required this.language,
    this.scroll,
    this.dictionary,
    this.onSpeak,
    this.book,
  });
  final String text, language;
  final ScrollController? scroll;
  final Dictionary? dictionary;
  final Future<void> Function(String text)? onSpeak;

  /// The book the word is in, kept with it in My Words.
  final String? book;

  @override
  State<DefinitionSheet> createState() => _DefinitionSheetState();
}

class _DefinitionSheetState extends State<DefinitionSheet> {
  /// Senses shown per part of speech; WordNet has dozens for common verbs.
  static const _senses = 8;

  /// The words looked up in this sheet, the one shown last.
  late final _trail = [widget.text];
  late Future<Definition?> _definition = _define();

  String get text => _trail.last;
  Dictionary get _dictionary => widget.dictionary ?? Dictionary.instance;

  Future<Definition?> _define() =>
      _dictionary.define(text, language: widget.language);

  void _show(void Function() change) {
    setState(() {
      change();
      _definition = _define();
    });
    final scroll = widget.scroll;
    if (scroll != null && scroll.hasClients) scroll.jumpTo(0);
  }

  void _lookUp(String word) {
    if (word.toLowerCase() == text.toLowerCase()) return;
    _show(() => _trail.add(word));
  }

  void _back() => _show(_trail.removeLast);

  Uri get _wiktionary => Uri.https(
    'en.wiktionary.org',
    '/wiki/Special:Search',
    {'search': text.contains(' ') ? text : text.toLowerCase(), 'go': 'Go'},
  );

  static String _sourceNote(DictionarySource source) => switch (source) {
    DictionarySource.builtIn =>
      'From the built-in dictionary (WordNet). For more words, download '
          'the full dictionary in Settings.',
    DictionarySource.full => 'From Wiktionary, downloaded to this device.',
    DictionarySource.online => 'From Wiktionary online.',
  };

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final muted = theme.colorScheme.onSurfaceVariant;
    final side = Space.margin(MediaQuery.sizeOf(context).width);
    final onSpeak = widget.onSpeak;
    return PopScope(
      // Back goes to the word before, then closes the sheet.
      canPop: _trail.length == 1,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && _trail.length > 1) _back();
      },
      child: FutureBuilder<Definition?>(
        future: _definition,
        builder: (context, snap) {
          final definition = snap.data;
          final done = snap.connectionState == ConnectionState.done;
          return ListView(
            controller: widget.scroll,
            padding: EdgeInsets.fromLTRB(side, 0, side, Space.xxl),
            children: [
              Row(
                children: [
                  if (_trail.length > 1)
                    IconButton(
                      key: const Key('definition-back'),
                      tooltip: 'Back to ${_trail[_trail.length - 2]}',
                      icon: const Icon(CupertinoIcons.chevron_back),
                      onPressed: _back,
                    ),
                  Expanded(child: Text(text, style: TextStyles.title2)),
                  if (definition != null)
                    SaveWordButton(
                      key: const Key('definition-sheet-save'),
                      word: text,
                      language: widget.language,
                      book: widget.book,
                    ),
                  if (onSpeak != null && definition != null)
                    IconButton(
                      key: const Key('definition-sheet-speak'),
                      tooltip: 'Read aloud',
                      icon: const Icon(CupertinoIcons.speaker_2),
                      onPressed: () =>
                          onSpeak(spokenDefinition(definition, meanings: 3)),
                    ),
                ],
              ),
              const SizedBox(height: Space.s),
              if (!done)
                const Padding(
                  padding: EdgeInsets.symmetric(vertical: Space.xl),
                  child: CupertinoActivityIndicator(),
                )
              else if (definition == null)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: Space.l),
                  child: Text(
                    'No definition found.',
                    style: TextStyles.body.copyWith(color: muted),
                  ),
                )
              else
                for (final m in definition.meanings) ...[
                  const SizedBox(height: Space.m),
                  Text(
                    m.lemma == null
                        ? m.partOfSpeech
                        : '${m.partOfSpeech} · ${m.lemma}',
                    style: TextStyles.subheadline.copyWith(
                      color: muted,
                      fontStyle: FontStyle.italic,
                    ),
                  ),
                  for (var i = 0; i < m.senses.length && i < _senses; i++)
                    Padding(
                      padding: const EdgeInsets.only(top: Space.s),
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          SizedBox(
                            width: 24,
                            child: Text('${i + 1}.', style: TextStyles.body),
                          ),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                LookUpText(
                                  m.senses[i].definition,
                                  style: TextStyles.body.copyWith(
                                    color: theme.colorScheme.onSurface,
                                  ),
                                  onWord: _lookUp,
                                ),
                                if (m.senses[i].example case final e?)
                                  Padding(
                                    padding: const EdgeInsets.only(top: 2),
                                    child: LookUpText(
                                      e,
                                      style: TextStyles.callout.copyWith(
                                        color: muted,
                                        fontStyle: FontStyle.italic,
                                      ),
                                      onWord: _lookUp,
                                    ),
                                  ),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
                ],
              if (done) ...[
                const SizedBox(height: Space.xl),
                Padding(
                  padding: const EdgeInsets.only(bottom: Space.s),
                  child: Text(
                    [
                      if (definition != null) 'Tap a word to look it up.',
                      if (definition != null) _sourceNote(definition.source),
                    ].join(' '),
                    style: TextStyles.footnote.copyWith(color: muted),
                  ),
                ),
                Align(
                  alignment: Alignment.centerLeft,
                  child: TextButton.icon(
                    onPressed: () => launchUrl(
                      _wiktionary,
                      mode: LaunchMode.externalApplication,
                    ),
                    icon: const Icon(CupertinoIcons.arrow_up_right_square),
                    label: const Text('Open in Wiktionary'),
                  ),
                ),
              ],
            ],
          );
        },
      ),
    );
  }
}

/// Text whose words can be tapped, each calling [onWord] with the word.
class LookUpText extends StatefulWidget {
  const LookUpText(this.text, {super.key, required this.onWord, this.style});
  final String text;
  final TextStyle? style;
  final ValueChanged<String> onWord;

  @override
  State<LookUpText> createState() => _LookUpTextState();
}

class _LookUpTextState extends State<LookUpText> {
  static final _word = RegExp(r"\p{L}[\p{L}\p{M}'’\-]*", unicode: true);
  final _taps = <TapGestureRecognizer>[];
  List<InlineSpan> _spans = const [];

  @override
  void initState() {
    super.initState();
    _build();
  }

  @override
  void didUpdateWidget(LookUpText old) {
    super.didUpdateWidget(old);
    if (old.text != widget.text) _build();
  }

  void _build() {
    _dispose();
    final spans = <InlineSpan>[];
    var at = 0;
    for (final m in _word.allMatches(widget.text)) {
      if (m.start > at) {
        spans.add(TextSpan(text: widget.text.substring(at, m.start)));
      }
      final word = Dictionary.lookupText(m[0]!, words: 1);
      if (word == null) {
        spans.add(TextSpan(text: m[0]));
      } else {
        final tap = TapGestureRecognizer()..onTap = () => widget.onWord(word);
        _taps.add(tap);
        spans.add(TextSpan(text: m[0], recognizer: tap));
      }
      at = m.end;
    }
    if (at < widget.text.length) {
      spans.add(TextSpan(text: widget.text.substring(at)));
    }
    _spans = spans;
  }

  void _dispose() {
    for (final t in _taps) {
      t.dispose();
    }
    _taps.clear();
  }

  @override
  void dispose() {
    _dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) =>
      Text.rich(TextSpan(children: _spans), style: widget.style);
}

/// Saves a word to My Words, or takes it out again.
class SaveWordButton extends StatefulWidget {
  const SaveWordButton({
    super.key,
    required this.word,
    this.language = 'en',
    this.book,
    this.color,
    this.size,
    this.words,
  });
  final String word, language;
  final String? book;
  final Color? color;
  final double? size;
  final WordList? words;

  @override
  State<SaveWordButton> createState() => _SaveWordButtonState();
}

class _SaveWordButtonState extends State<SaveWordButton> {
  WordList get words => widget.words ?? WordList.instance;

  @override
  void initState() {
    super.initState();
    words.load();
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: words,
    builder: (context, _) {
      final saved = words.contains(widget.word);
      return IconButton(
        tooltip: saved ? 'Remove from My Words' : 'Save to My Words',
        padding: widget.size == null ? null : EdgeInsets.zero,
        iconSize: widget.size,
        color: widget.color,
        isSelected: saved,
        icon: const Icon(CupertinoIcons.rectangle_stack_badge_plus),
        selectedIcon: const Icon(CupertinoIcons.rectangle_stack_fill),
        onPressed: () {
          if (saved) {
            words.remove(widget.word);
          } else {
            words.add(
              widget.word,
              language: widget.language,
              book: widget.book,
            );
          }
          ScaffoldMessenger.maybeOf(context)
            ?..hideCurrentSnackBar()
            ..showSnackBar(
              SnackBar(
                content: Text(
                  saved
                      ? 'Removed “${widget.word}” from My Words.'
                      : 'Saved “${widget.word}” to My Words.',
                ),
                duration: const Duration(seconds: 2),
              ),
            );
        },
      );
    },
  );
}
