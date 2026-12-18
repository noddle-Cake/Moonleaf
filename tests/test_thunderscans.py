from io import BytesIO
from pathlib import Path
from types import SimpleNamespace
from zipfile import ZipFile

import pytest
from bs4 import BeautifulSoup

from extractors.base import ExtractionError, LockedChapterError
from extractors.registry import get_extractor
from extractors.thunderscans import ThunderscansExtractor
from services.extraction import ExtractionService

ROOT = 'https://en-thunderscans.com'
BOOK = f'{ROOT}/comics/harbor-lights-novel/'
FIRST = f'{ROOT}/harbor-lights-novel-chapter-1/'
SECOND = f'{ROOT}/harbor-lights-novel-chapter-2/'
LOCKED = f'{ROOT}/harbor-lights-novel-chapter-3/'


def fixture(name):
    return (Path(__file__).parent / 'fixtures' / 'thunderscans' / f'{name}.html').read_text()


def soup(source):
    return BeautifulSoup(source, 'html.parser')


def test_book_metadata_starts_at_first_free_chapter():
    extractor = get_extractor(BOOK)
    assert isinstance(extractor, ThunderscansExtractor)
    assert extractor.parse_book(soup(fixture('book')), BOOK) == {
        'title': 'Harbor Lights', 'author': 'Mira Song',
        'description': 'A lighthouse keeper. A storm at sea.',
        'cover_url': f'{ROOT}/wp-content/uploads/harbor.webp', 'chapter_1': FIRST,
    }
    assert extractor.is_chapter(SECOND) and extractor.is_chapter(f'{ROOT}/x-chapter-24-1/')
    assert not extractor.is_chapter(BOOK)
    assert not ThunderscansExtractor.supports('https://en-thunderscans.com.evil.test/x-chapter-1/')


def test_comics_are_refused():
    comic = fixture('book').replace('<i>Novel</i>', '<i>Manhwa</i>')
    with pytest.raises(ExtractionError, match='manhwa, not a novel'):
        ThunderscansExtractor().parse_book(soup(comic), BOOK)


def test_chapter_text_title_and_next_link():
    chapter = ThunderscansExtractor().parse_chapter(soup(fixture('chapter')), FIRST, 1)
    assert chapter.title == 'Chapter 1'
    assert chapter.next_url == SECOND
    assert [p.get_text() for p in soup(chapter.html).select('p')] == [
        'First paragraph.', 'Second paragraph.', 'Third paragraph.']
    assert '<em>paragraph</em>' in chapter.html
    assert 'advertisement' not in chapter.html


def test_locked_chapter_and_navigation_guard():
    with pytest.raises(LockedChapterError):
        ThunderscansExtractor().parse_chapter(soup(fixture('locked')), LOCKED, 3)
    source = fixture('chapter').replace('harbor-lights-novel-chapter-2', 'other-novel-chapter-2')
    with pytest.raises(ExtractionError, match='leaves this novel'):
        ThunderscansExtractor().parse_chapter(soup(source), FIRST, 1)


def test_download_stops_at_the_first_locked_chapter():
    pages = {BOOK: fixture('book'), FIRST: fixture('chapter'), SECOND: fixture('final'),
             LOCKED: fixture('locked')}
    calls = []

    class Session:
        def get(self, url, timeout):
            calls.append(url)
            return SimpleNamespace(content=pages[url].encode(), url=url, raise_for_status=lambda: None)

    extractor = ThunderscansExtractor(session=Session())
    service = ExtractionService(lambda url: extractor)
    metadata = service.detect_book(SECOND)
    assert metadata['url'] == BOOK
    result = service.extract_book(BOOK, metadata['title'], metadata['author'], FIRST, cover_bytes=b'')
    assert calls == [SECOND, BOOK, FIRST, SECOND, LOCKED]
    with ZipFile(BytesIO(result)) as archive:
        names = [n for n in archive.namelist() if n.startswith('EPUB/chapter-')]
        assert names == ['EPUB/chapter-00001.xhtml', 'EPUB/chapter-00002.xhtml']


def test_novellunar_needs_the_app():
    with pytest.raises(ValueError, match='Novellunar asks visitors'):
        get_extractor('https://novellunar.com/novel/the-quiet-orbit')
