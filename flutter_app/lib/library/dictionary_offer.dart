import 'dart:async';

import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../reader/full_dictionary.dart';
import '../reader/word_list.dart';
import '../ui/components.dart';
import '../ui/tokens.dart';
import 'words_screen.dart';

const _offeredKey = 'moonleaf_full_dictionary_offered';

/// Offers the full dictionary once, when the app opens, if it isn't
/// downloaded yet. It can also be downloaded later in Settings.
Future<void> offerFullDictionaryOnce(
  BuildContext context, {
  FullDictionaryStore? store,
}) async {
  final dictionary = store ?? FullDictionaryStore.instance;
  if (!fullDictionarySupported) return;
  final prefs = await SharedPreferences.getInstance();
  if (prefs.getBool(_offeredKey) ?? false) return;
  await dictionary.check();
  if (!dictionary.available || dictionary.status != DictionaryStatus.missing) {
    return;
  }
  if (!context.mounted) return;
  await prefs.setBool(_offeredKey, true);
  if (!context.mounted) return;
  final download = await showAppleSheet<bool>(
    context: context,
    builder: (context, _) => const _Offer(),
  );
  if (!(download ?? false)) return;
  // Runs in the background, even with the app closed on Android; progress
  // is in the notification and in Settings.
  unawaited(dictionary.download());
  if (context.mounted) {
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        const SnackBar(
          content: Text(
            'Downloading the dictionary in the background. Keep reading; '
            'it’s used as soon as it’s ready.',
          ),
        ),
      );
  }
}

class _Offer extends StatelessWidget {
  const _Offer();

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final side = Space.margin(MediaQuery.sizeOf(context).width);
    return SafeArea(
      top: false,
      child: SingleChildScrollView(
        padding: EdgeInsets.fromLTRB(side + 8, 8, side + 8, 24),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Icon(CupertinoIcons.book, size: 44, color: p.accent),
            const SizedBox(height: 12),
            Text(
              'Get the Full Dictionary?',
              textAlign: TextAlign.center,
              style: TextStyles.title2.copyWith(
                color: p.label,
                fontFamily: 'Fraunces',
              ),
            ),
            const SizedBox(height: 10),
            Text(
              'Hold a word while reading to see what it means. Moonleaf has '
              'a dictionary built in that works offline. The full dictionary, '
              'from Wiktionary, also knows slang, names, archaic words and '
              'many more meanings, and works offline too.',
              textAlign: TextAlign.center,
              style: TextStyles.body.copyWith(color: p.secondaryLabel),
            ),
            const SizedBox(height: 8),
            Text(
              'Download once ($fullDictionarySize MB). You can also do this '
              'later in Settings.',
              textAlign: TextAlign.center,
              style: TextStyles.footnote.copyWith(color: p.secondaryLabel),
            ),
            const SizedBox(height: 24),
            CapsuleButton(
              key: const Key('dictionary-offer-download'),
              label: 'Download ($fullDictionarySize MB)',
              onPressed: () => Navigator.pop(context, true),
            ),
            const SizedBox(height: 8),
            TextButton(
              key: const Key('dictionary-offer-later'),
              onPressed: () => Navigator.pop(context, false),
              child: const Text('Not Now'),
            ),
          ],
        ),
      ),
    );
  }
}

/// The Dictionary section in Settings: My Words, and the full dictionary's
/// download, progress, or removal.
class FullDictionarySection extends StatefulWidget {
  const FullDictionarySection({super.key, this.store});
  final FullDictionaryStore? store;

  @override
  State<FullDictionarySection> createState() => _FullDictionarySectionState();
}

class _FullDictionarySectionState extends State<FullDictionarySection> {
  FullDictionaryStore get store => widget.store ?? FullDictionaryStore.instance;

  @override
  void initState() {
    super.initState();
    store.check();
    WordList.instance.load();
  }

  Future<void> _remove() async {
    final ok = await showCupertinoDialog<bool>(
      context: context,
      builder: (context) => CupertinoAlertDialog(
        title: const Text('Remove the Full Dictionary?'),
        content: const Text(
          'Words will be looked up in the built-in dictionary. You can '
          'download it again at any time.',
        ),
        actions: [
          CupertinoDialogAction(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancel'),
          ),
          CupertinoDialogAction(
            isDestructiveAction: true,
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Remove'),
          ),
        ],
      ),
    );
    if (ok ?? false) await store.remove();
  }

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    return ListenableBuilder(
      listenable: Listenable.merge([store, WordList.instance]),
      builder: (context, _) {
        final learning = WordList.instance.learning.length;
        final words = GroupedRow(
          key: const Key('settings-words'),
          icon: CupertinoIcons.rectangle_stack,
          title: 'My Words',
          subtitle: 'Words you saved to learn, and a review',
          value: learning == 0 ? null : '$learning',
          chevron: true,
          onTap: () => openWords(context),
        );
        final Widget row;
        switch (store.status) {
          case DictionaryStatus.ready:
            row = GroupedRow(
              key: const Key('dictionary-remove'),
              icon: CupertinoIcons.book_fill,
              title: 'Full Dictionary',
              subtitle: 'Downloaded · Tap to remove',
              onTap: _remove,
            );
          case DictionaryStatus.downloading:
            row = GroupedRow(
              key: const Key('dictionary-cancel'),
              icon: CupertinoIcons.arrow_down_circle,
              title: 'Downloading Dictionary…',
              subtitle: '${(store.progress * 100).round()}% · Tap to cancel',
              trailing: SizedBox(
                width: 22,
                height: 22,
                child: CircularProgressIndicator(
                  strokeWidth: 2.5,
                  value: store.progress == 0 ? null : store.progress,
                ),
              ),
              onTap: store.cancel,
            );
          case DictionaryStatus.missing:
          case DictionaryStatus.failed:
            row = GroupedRow(
              key: const Key('dictionary-download'),
              icon: CupertinoIcons.cloud_download,
              title: 'Download Full Dictionary',
              subtitle: store.error ?? 'Wiktionary, $fullDictionarySize MB',
              trailing: Icon(
                CupertinoIcons.arrow_down,
                size: 16,
                color: p.tertiaryLabel,
              ),
              onTap: store.download,
            );
        }
        final full = fullDictionarySupported && store.available;
        return GroupedSection(
          header: 'Dictionary',
          footer: full
              ? 'Hold a word while reading to see its meaning, and tap the '
                    'Save to My Words to keep it. Both dictionaries work offline; '
                    'the full one knows more words. Wiktionary text is available '
                    'under CC BY-SA 4.0.'
              : 'Hold a word while reading to see its meaning, and tap the '
                    'Save to My Words to keep it.',
          children: [words, if (full) row],
        );
      },
    );
  }
}
