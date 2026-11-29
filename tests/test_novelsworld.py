from io import BytesIO
from pathlib import Path
from types import SimpleNamespace
from zipfile import ZipFile

import pytest
from bs4 import BeautifulSoup

from extractors.base import ExtractionError
from extractors.novelsworld import NovelsWorldExtractor
from extractors.registry import get_extractor
from services.extraction import ExtractionService

ROOT = 'https://novelsworld.org'
BOOK = f'{ROOT}/novel/lantern-keeper'
FIRST = f'{BOOK}/chapter-1-the-bell'
SECOND = f'{BOOK}/chapter-2-fog'


def fixture(name):
    return (Path(__file__).parent / 'fixtures' / 'novelsworld' / f'{name}.html').read_text()


def soup(source):
    return BeautifulSoup(source, 'html.parser')


def test_book_metadata_and_chapter_urls():
    extractor = get_extractor(BOOK)
    assert isinstance(extractor, NovelsWorldExtractor)
    assert extractor.parse_book(soup(fixture('book')), BOOK) == {
        'title': 'The Lantern Keeper', 'author': 'Lin Wei',
        'description': 'A keeper and a bell. A quiet harbor.',
        'cover_url': 'https://assets.novelsworld.org/covers/lantern.jpg', 'chapter_1': FIRST,
    }
    assert extractor.novel_url(SECOND + '?x=1') == BOOK
    assert not extractor.is_chapter(BOOK)
    assert NovelsWorldExtractor.supports(BOOK.replace('://', '://www.'))
    assert not NovelsWorldExtractor.supports('https://novelsworld.org.evil.test/novel/x')


def test_chapter_text_title_and_next_link():
    chapter = NovelsWorldExtractor().parse_chapter(soup(fixture('chapter')), FIRST, 1)
    assert chapter.title == 'Chapter 1: The Bell'
    assert chapter.next_url == SECOND
    assert [p.get_text() for p in soup(chapter.html).select('p') if p.get_text()] == [
        'First paragraph.', 'Second paragraph.', 'Third paragraph.']
    assert '<em>paragraph</em>' in chapter.html
    assert 'advertisement' not in chapter.html
    assert 'Lantern Keeper' not in chapter.html
    assert 'Log in' not in chapter.html


def test_final_chapter_and_missing_metadata():
    assert NovelsWorldExtractor().parse_chapter(soup(fixture('final')), SECOND, 2).next_url is None
    with pytest.raises(ExtractionError):
        NovelsWorldExtractor().parse_book(soup('<h1>Not a story</h1>'), BOOK)


@pytest.mark.parametrize('source', [
    '', '<h1>404</h1>', '<article><div class="max-w-none"> <p></p></div></article>',
    '<article><div class="max-w-none"><script>x()</script></div></article>',
])
def test_missing_or_empty_content_fails(source):
    with pytest.raises(ExtractionError):
        NovelsWorldExtractor().parse_chapter(soup(source), FIRST, 1)


@pytest.mark.parametrize('next_url', [
    'https://evil.test/novel/lantern-keeper/chapter-2-fog',
    '/novel/other/chapter-2', '/login',
])
def test_navigation_cannot_leave_story(next_url):
    source = fixture('chapter').replace('/novel/lantern-keeper/chapter-2-fog', next_url)
    with pytest.raises(ExtractionError, match='leaves this novel'):
        NovelsWorldExtractor().parse_chapter(soup(source), FIRST, 1)
    book = fixture('book').replace('/novel/lantern-keeper/chapter-1-the-bell', next_url)
    with pytest.raises(ExtractionError):
        NovelsWorldExtractor().parse_book(soup(book), BOOK)


def test_detect_from_chapter_and_build_epub():
    pages = {BOOK: fixture('book'), FIRST: fixture('chapter'), SECOND: fixture('final')}
    calls = []

    class Session:
        def get(self, url, timeout):
            calls.append(url)
            return SimpleNamespace(content=pages[url].encode(), url=url, raise_for_status=lambda: None)

    extractor = NovelsWorldExtractor(session=Session())
    service = ExtractionService(lambda url: extractor)
    metadata = service.detect_book(SECOND)
    assert metadata['url'] == BOOK
    assert metadata['chapter_1'] == FIRST
    result = service.extract_book(BOOK, metadata['title'], metadata['author'], FIRST, cover_bytes=b'')
    assert calls == [BOOK, FIRST, SECOND]
    with ZipFile(BytesIO(result)) as archive:
        chapter = archive.read('EPUB/chapter-00001.xhtml').decode()
        assert chapter.index('First') < chapter.index('Second') < chapter.index('Third')
        assert b'The end.' in archive.read('EPUB/chapter-00002.xhtml')
