part of '../library_screen.dart';

extension _LibraryTab on _LibraryScreenState {
  Widget _libraryTab() {
    final p = Palette.of(context);
    final query = _search.text.trim().toLowerCase();
    final novels =
        store.novels
            .where(
              (n) =>
                  (_shelf == 'All' || n.shelf == _shelf) &&
                  '${n.title} ${n.author} ${n.source}'.toLowerCase().contains(
                    query,
                  ),
            )
            .toList()
          ..sort(
            store.sortByTitle
                ? (a, b) =>
                      a.title.toLowerCase().compareTo(b.title.toLowerCase())
                : (a, b) => b.addedAt.compareTo(a.addedAt),
          );
    final width = MediaQuery.sizeOf(context).width;
    final side = Space.margin(width);
    return _page(
      title: 'Library',
      actions: [
        IconButton(
          tooltip: 'Add a novel',
          icon: const Icon(CupertinoIcons.add),
          onPressed: _add,
        ),
        PopupMenuButton<String>(
          tooltip: 'Library options',
          icon: const Icon(CupertinoIcons.ellipsis_circle),
          onSelected: (v) => switch (v) {
            'grid' => _save(store.setAppearance(grid: !store.grid)),
            'sort' => _save(
              store.setAppearance(sortByTitle: !store.sortByTitle),
            ),
            'import' => importEpub(context, store),
            _ => null,
          },
          itemBuilder: (_) => [
            PopupMenuItem(
              value: 'grid',
              child: MenuLabel(
                store.grid ? 'Show as List' : 'Show as Grid',
                store.grid
                    ? CupertinoIcons.list_bullet
                    : CupertinoIcons.square_grid_2x2,
              ),
            ),
            PopupMenuItem(
              value: 'sort',
              child: MenuLabel(
                store.sortByTitle ? 'Sort by Date Added' : 'Sort by Title',
                CupertinoIcons.arrow_up_arrow_down,
              ),
            ),
            const PopupMenuDivider(),
            const PopupMenuItem(
              value: 'import',
              child: MenuLabel('Open an EPUB File', CupertinoIcons.doc),
            ),
          ],
        ),
      ],
      slivers: [
        if (store.novels.isNotEmpty) ...[
          SliverToBoxAdapter(
            child: Padding(
              padding: EdgeInsets.fromLTRB(side, 4, side, 8),
              child: CupertinoSearchTextField(
                key: const Key('library-search'),
                controller: _search,
                placeholder: 'Titles, authors and sources',
                suffixIcon: const Icon(
                  CupertinoIcons.xmark_circle_fill,
                  semanticLabel: 'Clear search',
                ),
                style: TextStyles.body.copyWith(color: p.label),
                onChanged: (_) => _rebuild(),
              ),
            ),
          ),
          SliverToBoxAdapter(
            child: SizedBox(
              height: 52,
              child: ListView(
                scrollDirection: Axis.horizontal,
                padding: EdgeInsets.symmetric(horizontal: side, vertical: 6),
                children: [
                  for (final s in ['All', ...shelves])
                    Padding(
                      padding: const EdgeInsets.only(right: 8),
                      child: ChoiceChip(
                        showCheckmark: false,
                        label: Text(
                          '$s  ${s == 'All' ? store.novels.length : store.novels.where((n) => n.shelf == s).length}',
                        ),
                        selected: _shelf == s,
                        onSelected: (_) {
                          _shelf = s;
                          _rebuild();
                        },
                      ),
                    ),
                ],
              ),
            ),
          ),
        ],
        if (novels.isEmpty)
          _empty(
            icon: CupertinoIcons.book,
            title: store.novels.isEmpty
                ? 'Your next story starts here'
                : 'Nothing here yet',
            message: store.novels.isEmpty
                ? 'In your browser, share a story or chapter to Moonleaf, or '
                      'tap + to paste its link. You can also open an EPUB '
                      'file you already have.'
                : query.isNotEmpty
                ? 'Try another title, author or source.'
                : 'Long-press a book to move it to this shelf.',
            action: store.novels.isEmpty ? 'Browse Sources' : null,
            onAction: () => _go(_Tab.search),
          )
        // At very large text sizes covers can't fit their captions, so the
        // library uses the list layout (Apple's Dynamic Type guidance).
        else if (store.grid &&
            MediaQuery.textScalerOf(context).scale(10) / 10 <= 1.35)
          SliverPadding(
            padding: EdgeInsets.fromLTRB(side, 8, side, 0),
            sliver: SliverGrid.builder(
              key: const Key('library-grid'),
              gridDelegate: _coverGrid(width, side),
              itemCount: novels.length,
              itemBuilder: (context, i) => _cover(novels[i]),
            ),
          )
        else
          SliverList.builder(
            itemCount: novels.length,
            itemBuilder: (context, i) => _row(
              novels[i],
              subtitle: [
                novels[i].source,
                novels[i].shelf,
                if ((novels[i].progress ?? 0) > 0.001)
                  '${(novels[i].progress! * 100).round()}% read',
              ].join(' · '),
            ),
          ),
      ],
    );
  }

  /// Cover cells: a 2:3 cover, then room for a two-line title and one
  /// line below it, so every cover in a row is the same size and the
  /// titles line up.
  SliverGridDelegate _coverGrid(double width, double side) {
    const spacing = 14.0;
    final usable = width - side * 2;
    // Two columns on slim phones, more as space allows.
    final maxExtent = width < 400 ? usable / 2 : 180.0;
    final columns = math.max(
      1,
      ((usable + spacing) / (maxExtent + spacing)).ceil(),
    );
    final tile = (usable - spacing * (columns - 1)) / columns;
    final text = MediaQuery.textScalerOf(context);
    double line(TextStyle style) =>
        text.scale(style.fontSize!) * (style.height ?? 1.2);
    final caption =
        8 + line(TextStyles.footnote) * 2 + line(TextStyles.caption1);
    return SliverGridDelegateWithFixedCrossAxisCount(
      crossAxisCount: columns,
      crossAxisSpacing: spacing,
      mainAxisSpacing: 18,
      mainAxisExtent: tile * 1.5 + caption + 2,
    );
  }

  Widget _cover(LibraryNovel novel) {
    final p = Palette.of(context);
    final status = widget.downloads?.statusOf(novel.url);
    return Semantics(
      button: true,
      label: '${_resumes(novel) ? 'Resume' : 'Open'} ${novel.title}',
      child: GestureDetector(
        key: ValueKey(novel.url),
        onTap: () => _tap(novel),
        onLongPress: () => _actions(novel),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            AspectRatio(
              aspectRatio: 2 / 3,
              child: Stack(
                fit: StackFit.expand,
                children: [
                  NovelCover(novel: novel),
                  if (status != null)
                    Positioned(top: 8, right: 8, child: _DownloadBadge(status)),
                ],
              ),
            ),
            const SizedBox(height: 8),
            Text(
              novel.title,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: TextStyles.footnote.copyWith(
                color: p.label,
                fontWeight: FontWeight.w600,
              ),
            ),
            Text(
              (novel.progress ?? 0) > 0.001
                  ? '${(novel.progress! * 100).round()}%'
                  : novel.author.isEmpty
                  ? novel.source
                  : novel.author,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyles.caption1.copyWith(color: p.secondaryLabel),
            ),
          ],
        ),
      ),
    );
  }
}
