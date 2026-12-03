part of '../library_screen.dart';

extension _ReadingTab on _LibraryScreenState {
  Widget _readingTab() {
    // The sections are the shelves, so they agree with the Library's chips.
    final books = store.novels.toList()
      ..sort(
        (a, b) => (b.openedAt ?? b.addedAt).compareTo(a.openedAt ?? a.addedAt),
      );
    final inProgress = [
      for (final n in books)
        if (n.shelf == 'Reading') n,
    ];
    final finished = [
      for (final n in books)
        if (n.shelf == 'Completed') n,
    ];
    final recent = [
      for (final n in books)
        if (n.shelf == 'Plan to read' && n.openedAt != null) n,
    ];
    String date(LibraryNovel n) =>
        MaterialLocalizations.of(context)
            .formatMediumDate(n.openedAt ?? n.addedAt);
    Widget resume(LibraryNovel n) => IconButton(
      tooltip: 'Resume ${n.title}',
      icon: const Icon(CupertinoIcons.play_circle_fill, size: 30),
      onPressed: () =>
          readNovel(context, store, n, downloads: widget.downloads),
    );
    return _page(
      title: 'Reading',
      actions: [
        IconButton(
          key: const Key('open-words'),
          tooltip: 'My Words',
          icon: const Icon(CupertinoIcons.rectangle_stack),
          onPressed: () => openWords(context),
        ),
      ],
      slivers: [
        if (inProgress.isEmpty && finished.isEmpty && recent.isEmpty)
          _empty(
            icon: CupertinoIcons.book,
            title: 'Every story leaves a trail',
            message:
                'Books you open appear here with your progress, so you can '
                'pick up where you left off.',
          )
        else ...[
          if (inProgress.isNotEmpty)
            SliverToBoxAdapter(
              child: GroupedSection(
                header: 'Continue Reading',
                children: [
                  for (final n in inProgress)
                    _row(
                      n,
                      subtitle:
                          '${((n.progress ?? 0) * 100).round()}% · ${date(n)}',
                      progress: n.progress,
                      trailing: n.epub == null ? null : resume(n),
                    ),
                ],
              ),
            ),
          if (recent.isNotEmpty)
            SliverToBoxAdapter(
              child: GroupedSection(
                header: 'Recently Opened',
                children: [
                  for (final n in recent)
                    _row(n, subtitle: '${n.source} · ${date(n)}'),
                ],
              ),
            ),
          if (finished.isNotEmpty)
            SliverToBoxAdapter(
              child: GroupedSection(
                header: 'Finished',
                children: [
                  for (final n in finished)
                    _row(n, subtitle: '${n.source} · ${date(n)}'),
                ],
              ),
            ),
        ],
      ],
    );
  }
}
