"""Novels World's free chapters."""
from copy import deepcopy
from urllib.parse import urlsplit

from .base import BaseExtractor, Chapter, ExtractionError


class NovelsWorldExtractor(BaseExtractor):
    hosts = ("novelsworld.org", "www.novelsworld.org")

    def is_chapter(self, url):
        parts = self.segments(url)
        return len(parts) == 3 and parts[0] == "novel"

    def novel_url_from_path(self, url):
        if not self.is_chapter(url):
            return None
        parsed = urlsplit(url)
        return f"{parsed.scheme}://{parsed.netloc}/novel/{self.segments(url)[1]}"

    def novel_url_from_chapter(self, soup, url):
        return self.novel_url_from_path(url)

    def _same_novel(self, book, chapter):
        a, b = self.segments(book), self.segments(chapter)
        return (len(a) >= 2 and a[0] == "novel" and self.supports(chapter)
                and self.is_chapter(chapter) and a[1] == b[1])

    def parse_book(self, soup, url):
        heading = soup.select_one("h1")
        first = next((a for a in soup.select('a[href*="/novel/"]')
                      if a.get_text(" ", strip=True) == "Start Reading"), None)
        first_url = self.link(url, first.get("href") if first else None)
        title = heading.get_text(" ", strip=True) if heading else ""
        if not title or not first_url or not self._same_novel(url, first_url):
            raise ExtractionError(f"Novels World book title or first-chapter link missing at {url}")
        author = soup.select_one('meta[name="author"]')
        cover = soup.select_one('meta[property="og:image"]')
        synopsis = next((h.find_next_sibling() for h in soup.select("h2")
                         if h.get_text(strip=True) == "Synopsis"), None)
        author = (author.get("content") or "").strip() if author else ""
        return {"title": title, "author": author or None,
                "chapter_1": first_url,
                "cover_url": self.link(url, cover.get("content") if cover else None),
                "description": synopsis.get_text(" ", strip=True) if synopsis else None}

    def parse_chapter(self, soup, url, count):
        content = soup.select_one("article .max-w-none")
        if content is None:
            raise ExtractionError(f"Novels World chapter text missing at {url}; "
                                  "only free chapters can be downloaded.")
        content = deepcopy(content)
        for unwanted in content.select("script, style, iframe, form"):
            unwanted.decompose()
        if not content.get_text(strip=True):
            raise ExtractionError(f"Novels World chapter text is empty at {url}")
        heading = soup.select_one("article header h1")
        # React splits "Chapter 1: Title" into several text nodes.
        title = " ".join(heading.get_text().split()) if heading else ""
        next_link = next((a for a in soup.select("a[href]")
                          if a.get_text(" ", strip=True) == "Next chapter"), None)
        next_url = self.link(url, next_link.get("href") if next_link else None)
        if next_url and not self._same_novel(url, next_url):
            raise ExtractionError(f"Novels World next link leaves this novel: {next_url}")
        return Chapter(title=title or f"Chapter {count}", html=content.decode_contents(),
                       next_url=next_url)
