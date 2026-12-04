import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../reader/book_files.dart';
import 'audiobook_jobs.dart';
import 'library_store.dart';
import 'reading.dart';

Future<void> configureNarrator(
  BuildContext context, {
  LibraryStore? store,
  LibraryNovel? novel,
}) async {
  final prefs = await SharedPreferences.getInstance();
  if (!context.mounted) return;
  await showDialog<void>(
    context: context,
    builder: (_) => _NarratorDialog(
      address: prefs.getString(narratorAddressKey) ?? defaultNarrator,
      store: store,
      novel: novel,
    ),
  );
}

class _NarratorDialog extends StatefulWidget {
  const _NarratorDialog({required this.address, this.store, this.novel});
  final String address;
  final LibraryStore? store;
  final LibraryNovel? novel;
  @override
  State<_NarratorDialog> createState() => _NarratorDialogState();
}

class _NarratorDialogState extends State<_NarratorDialog> {
  late final address = TextEditingController(text: widget.address);
  String engine = 'kokoro', attribution = 'ollama';
  String? error;
  bool busy = false;
  Future<void> submit() async {
    setState(() {
      busy = true;
      error = null;
    });
    try {
      final server = narratorUri(address.text).toString();
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(narratorAddressKey, server);
      if (widget.novel case final book?) {
        await AudiobookJobs.instance.start(
          widget.store!,
          book,
          server,
          engine,
          attribution,
        );
      }
      if (mounted) Navigator.pop(context);
    } catch (e) {
      if (mounted) {
        setState(() {
          busy = false;
          error = e.toString();
        });
      }
    }
  }

  @override
  void dispose() {
    address.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final request = widget.novel != null;
    return AlertDialog(
      title: Text(request ? 'Make audiobook' : 'Audiobook server'),
      scrollable: true,
      content: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          TextField(
            controller: address,
            autocorrect: false,
            keyboardType: TextInputType.url,
            decoration: const InputDecoration(
              labelText: 'Server address',
              hintText: 'https://…',
            ),
          ),
          if (request) ...[
            DropdownButtonFormField<String>(
              initialValue: engine,
              decoration: const InputDecoration(labelText: 'Voice engine'),
              items: const [
                DropdownMenuItem(value: 'kokoro', child: Text('Kokoro')),
                DropdownMenuItem(value: 'xtts-v2', child: Text('XTTS-v2')),
              ],
              onChanged: busy ? null : (v) => setState(() => engine = v!),
            ),
            DropdownButtonFormField<String>(
              initialValue: attribution,
              decoration: const InputDecoration(
                labelText: 'Assign speakers with',
              ),
              items: const [
                DropdownMenuItem(
                  value: 'ollama',
                  child: Text('Ollama (local)'),
                ),
                DropdownMenuItem(value: 'haiku', child: Text('Claude Haiku')),
              ],
              onChanged: busy ? null : (v) => setState(() => attribution = v!),
            ),
            const SizedBox(height: 12),
            Text(
              attribution == 'haiku'
                  ? 'The server sends passages from this book to Anthropic to identify speakers.'
                  : 'Your book will be sent to this server for recording.',
            ),
          ],
          if (error != null)
            Text(
              error!,
              style: TextStyle(color: Theme.of(context).colorScheme.error),
            ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: busy ? null : () => Navigator.pop(context),
          child: const Text('Cancel'),
        ),
        FilledButton(
          onPressed: busy ? null : submit,
          child: Text(request ? 'Send book' : 'Save'),
        ),
      ],
    );
  }
}

class AudiobookControls extends StatelessWidget {
  const AudiobookControls({super.key, required this.store, required this.book});
  final LibraryStore store;
  final LibraryNovel book;
  @override
  Widget build(BuildContext context) {
    final jobs = AudiobookJobs.instance;
    return ListenableBuilder(
      listenable: jobs,
      builder: (context, _) {
        final job = jobs.forBook(book.url);
        if (job != null && !job.failed) {
          return ListTile(
            leading: const Icon(Icons.headphones),
            title: const Text('Making audiobook'),
            subtitle: Text(job.detail),
          );
        }
        return Column(
          children: [
            if (job != null) Text(job.detail),
            OutlinedButton.icon(
              icon: const Icon(Icons.headphones),
              label: Text(
                book.recordingOutdated
                    ? 'Update audiobook'
                    : book.audioFile == null
                    ? 'Make audiobook'
                    : 'Change audiobook voice',
              ),
              onPressed: () =>
                  configureNarrator(context, store: store, novel: book),
            ),
            if (book.audioFile != null)
              TextButton(
                onPressed: () async {
                  try {
                    await store.setRecording(book.url, null);
                    bookSaved.add(book.epub!);
                    await deleteBook(book.audioFile!);
                  } catch (_) {
                    if (context.mounted) {
                      ScaffoldMessenger.of(context).showSnackBar(
                        const SnackBar(
                          content: Text('Could not remove the recording.'),
                        ),
                      );
                    }
                  }
                },
                child: const Text('Remove audio'),
              ),
          ],
        );
      },
    );
  }
}
