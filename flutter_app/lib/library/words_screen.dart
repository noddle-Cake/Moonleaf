import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';

import '../reader/definition_view.dart';
import '../reader/dictionary.dart';
import '../reader/word_list.dart';
import '../ui/components.dart';
import '../ui/tokens.dart';

/// Opens My Words: the words saved from the dictionary while reading.
Future<void> openWords(BuildContext context, {WordList? words}) =>
    Navigator.push(
      context,
      MaterialPageRoute<void>(builder: (_) => WordsScreen(words: words)),
    );

/// Words saved to learn, with a review, and the ones already learned.
class WordsScreen extends StatefulWidget {
  const WordsScreen({super.key, this.words, this.dictionary});
  final WordList? words;
  final Dictionary? dictionary;

  @override
  State<WordsScreen> createState() => _WordsScreenState();
}

class _WordsScreenState extends State<WordsScreen> {
  WordList get words => widget.words ?? WordList.instance;
  bool _showKnown = false;

  @override
  void initState() {
    super.initState();
    words.load();
  }

  Future<void> _review() => Navigator.push(
    context,
    MaterialPageRoute<void>(
      fullscreenDialog: true,
      builder: (_) => ReviewScreen(words: words, dictionary: widget.dictionary),
    ),
  );

  void _open(SavedWord w) => showDefinition(
    context,
    w.word,
    language: w.language,
    dictionary: widget.dictionary,
    book: w.book,
  );

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    return ListenableBuilder(
      listenable: words,
      builder: (context, _) {
        final learning = words.learning, known = words.known;
        final shown = _showKnown ? known : learning;
        return Scaffold(
          backgroundColor: p.background,
          appBar: AppBar(
            title: const Text('My Words'),
            actions: [
              if (learning.isNotEmpty)
                TextButton(
                  key: const Key('words-review'),
                  onPressed: _review,
                  child: const Text('Review'),
                ),
            ],
          ),
          body: ListView(
            padding: const EdgeInsets.only(bottom: Space.xxl),
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
                child: CupertinoSlidingSegmentedControl<bool>(
                  groupValue: _showKnown,
                  onValueChanged: (v) => setState(() => _showKnown = v!),
                  children: {
                    false: Text('Learning (${learning.length})'),
                    true: Text('Learned (${known.length})'),
                  },
                ),
              ),
              if (shown.isEmpty)
                Padding(
                  padding: const EdgeInsets.fromLTRB(32, 48, 32, 0),
                  child: Column(
                    children: [
                      Icon(
                        CupertinoIcons.rectangle_stack,
                        size: 44,
                        color: p.tertiaryLabel,
                      ),
                      const SizedBox(height: 12),
                      Text(
                        _showKnown
                            ? 'Words you learn in a review appear here.'
                            : 'Hold a word while reading, then tap Save '
                                  'to My Words to learn it here.',
                        textAlign: TextAlign.center,
                        style: TextStyles.subheadline.copyWith(
                          color: p.secondaryLabel,
                        ),
                      ),
                    ],
                  ),
                )
              else
                GroupedSection(
                  footer: 'Swipe a word to remove it.',
                  children: [
                    for (final w in shown)
                      Dismissible(
                        key: ValueKey('word-${w.word}'),
                        direction: DismissDirection.endToStart,
                        background: Container(
                          color: p.destructive,
                          alignment: Alignment.centerRight,
                          padding: const EdgeInsets.only(right: 20),
                          child: const Icon(
                            CupertinoIcons.delete,
                            color: Colors.white,
                          ),
                        ),
                        onDismissed: (_) => words.remove(w.word),
                        child: _WordRow(
                          word: w,
                          dictionary: widget.dictionary,
                          onTap: () => _open(w),
                          onToggle: () => words.setKnown(w.word, !w.known),
                        ),
                      ),
                  ],
                ),
            ],
          ),
        );
      },
    );
  }
}

/// The first meaning of [word], or '' if there is none.
Future<String> _shortMeaning(SavedWord word, Dictionary? dictionary) async {
  try {
    final d = await (dictionary ?? Dictionary.instance).define(
      word.word,
      language: word.language,
    );
    return d?.meanings.first.senses.first.definition ?? '';
  } catch (_) {
    return '';
  }
}

class _WordRow extends StatefulWidget {
  const _WordRow({
    required this.word,
    required this.onTap,
    required this.onToggle,
    this.dictionary,
  });
  final SavedWord word;
  final VoidCallback onTap, onToggle;
  final Dictionary? dictionary;

  @override
  State<_WordRow> createState() => _WordRowState();
}

class _WordRowState extends State<_WordRow> {
  late final _meaning = _shortMeaning(widget.word, widget.dictionary);

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final w = widget.word;
    return FutureBuilder<String>(
      future: _meaning,
      builder: (context, snap) => GroupedRow(
        title: w.word,
        subtitle: [
          if ((snap.data ?? '').isNotEmpty) snap.data!,
          if (w.book != null) 'From ${w.book}',
        ].join('\n'),
        onTap: widget.onTap,
        trailing: IconButton(
          tooltip: w.known ? 'Learn again' : 'Mark as learned',
          icon: Icon(
            w.known
                ? CupertinoIcons.checkmark_circle_fill
                : CupertinoIcons.checkmark_circle,
            color: w.known ? p.accent : p.tertiaryLabel,
          ),
          onPressed: widget.onToggle,
        ),
      ),
    );
  }
}

/// Flashcards for the words being learned: see the word, recall its
/// meaning, then reveal it and say whether you knew it.
class ReviewScreen extends StatefulWidget {
  const ReviewScreen({super.key, required this.words, this.dictionary});
  final WordList words;
  final Dictionary? dictionary;

  @override
  State<ReviewScreen> createState() => _ReviewScreenState();
}

class _ReviewScreenState extends State<ReviewScreen> {
  // Least reviewed first, so every word comes up.
  late final List<SavedWord> _cards = widget.words.learning
    ..sort((a, b) => a.reviews.compareTo(b.reviews));
  int _at = 0, _knew = 0;
  bool _revealed = false;

  Future<void> _answer(bool knew) async {
    final card = _cards[_at];
    if (knew) _knew++;
    setState(() {
      _at++;
      _revealed = false;
    });
    await widget.words.reviewed(card.word, knew: knew);
  }

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final side = Space.margin(MediaQuery.sizeOf(context).width);
    final done = _at >= _cards.length;
    return Scaffold(
      backgroundColor: p.background,
      appBar: AppBar(
        title: Text(done ? 'Review' : 'Word ${_at + 1} of ${_cards.length}'),
      ),
      body: SafeArea(
        child: Padding(
          padding: EdgeInsets.fromLTRB(side, 16, side, 24),
          child: done
              ? Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Icon(
                      CupertinoIcons.checkmark_seal,
                      size: 56,
                      color: p.accent,
                    ),
                    const SizedBox(height: 16),
                    Text(
                      'Review done',
                      textAlign: TextAlign.center,
                      style: TextStyles.title2.copyWith(color: p.label),
                    ),
                    const SizedBox(height: 8),
                    Text(
                      'You knew $_knew of ${_cards.length}. Words you knew '
                      'moved to Learned.',
                      textAlign: TextAlign.center,
                      style: TextStyles.body.copyWith(color: p.secondaryLabel),
                    ),
                    const SizedBox(height: 32),
                    CapsuleButton(
                      key: const Key('review-done'),
                      label: 'Done',
                      onPressed: () => Navigator.pop(context),
                    ),
                  ],
                )
              : _card(_cards[_at], p),
        ),
      ),
    );
  }

  Widget _card(SavedWord w, Palette p) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      Expanded(
        child: Material(
          color: p.cell,
          borderRadius: BorderRadius.circular(16),
          clipBehavior: Clip.antiAlias,
          child: _revealed
              ? DefinitionSheet(
                  key: ValueKey('review-${w.word}'),
                  text: w.word,
                  language: w.language,
                  dictionary: widget.dictionary,
                  book: w.book,
                )
              : InkWell(
                  key: const Key('review-reveal'),
                  onTap: () => setState(() => _revealed = true),
                  child: Center(
                    child: Padding(
                      padding: const EdgeInsets.all(24),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(
                            w.word,
                            textAlign: TextAlign.center,
                            style: TextStyles.largeTitle.copyWith(
                              color: p.label,
                              fontFamily: 'Fraunces',
                            ),
                          ),
                          if (w.book != null) ...[
                            const SizedBox(height: 8),
                            Text(
                              'From ${w.book}',
                              textAlign: TextAlign.center,
                              style: TextStyles.footnote.copyWith(
                                color: p.secondaryLabel,
                              ),
                            ),
                          ],
                          const SizedBox(height: 32),
                          Text(
                            'Think of what it means, then tap to check.',
                            textAlign: TextAlign.center,
                            style: TextStyles.subheadline.copyWith(
                              color: p.secondaryLabel,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
        ),
      ),
      const SizedBox(height: 16),
      if (!_revealed)
        CapsuleButton(
          key: const Key('review-show'),
          label: 'Show Meaning',
          onPressed: () => setState(() => _revealed = true),
        )
      else
        Row(
          children: [
            Expanded(
              child: OutlinedButton(
                key: const Key('review-again'),
                style: OutlinedButton.styleFrom(
                  minimumSize: const Size.fromHeight(50),
                ),
                onPressed: () => _answer(false),
                child: const Text('Still Learning'),
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: FilledButton(
                key: const Key('review-knew'),
                style: FilledButton.styleFrom(
                  minimumSize: const Size.fromHeight(50),
                ),
                onPressed: () => _answer(true),
                child: const Text('I Knew It'),
              ),
            ),
          ],
        ),
    ],
  );
}
