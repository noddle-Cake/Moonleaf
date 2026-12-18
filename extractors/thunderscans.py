"""Thunderscans novels (series marked [Novel]); coin-locked chapters end the download."""
import json
import re
from copy import deepcopy
from urllib.parse import urlsplit

from .base import BaseExtractor, Chapter, ExtractionError, LockedChapterError

_CHAPTER = re.compile(r"^(.+)-chapter-\d+(?:-\d+)*$")


class ThunderscansExtractor(BaseExtractor):
    hosts = ("en-thunderscans.com", "www.en-thunderscans.com")

    @staticmethod
    def series(slug: str) -> str | None:
        match = _CHAPTER.match(slug)
        return match.group(1) if match else None

    def is_chapter(self, url):
        parts = self.segments(url)
        return len(parts) == 1 and self.series(parts[0]) is not None

    def _is_series(self, url):
        parts = self.segments(url)
        return self.supports(url) and len(parts) == 2 and parts[0] == "comics"

    def _same_novel(self, a, b):
        sa, sb = self.segments(a), self.segments(b)
        return (self.supports(b) and len(sa) == 1 and len(sb) == 1
                and self.series(sa[0]) is not None and self.series(sa[0]) == self.series(sb[0]))

    def novel_url_from_chapter(self, soup, url):
        link = soup.select_one(".novel-series-link a[href]")
        linked = self.link(url, link.get("href") if link else None)
        if linked and self._is_series(linked):
            return linked
        series = self.series(self.segments(url)[0])
        parsed = urlsplit(url)
        return f"{parsed.scheme}://{parsed.netloc}/comics/{series}/" if series else None

    @staticmethod
    def _detail(soup, label):
        for detail in soup.select(".imptdt"):
            heading, value = detail.find("h1"), detail.find("i")
            if heading and value and heading.get_text(strip=True) == label:
                return value.get_text(" ", strip=True)
        return ""

    def parse_book(self, soup, url):
        kind = self._detail(soup, "Type")
        if kind and kind.lower() != "novel":
            raise ExtractionError(f"This Thunderscans series is a {kind.lower()}, not a novel. "
                                  "Look for the series marked [Novel].")
        heading = soup.select_one("h1.entry-title")
        title = re.sub(r"\s*\[Novel\]$", "", heading.get_text(" ", strip=True) if heading else "",
                       flags=re.IGNORECASE)
        free = []
        for item in soup.select("#chapterlist li[data-num]"):
            anchor = item.select_one("a[href]")
            link = self.link(url, anchor.get("href") if anchor else None)
            if link and self.is_chapter(link):
                try:
                    number = float(item["data-num"])
                except ValueError:
                    number = float("inf")
                free.append((number, link))
        if not title or not free:
            raise ExtractionError(f"Thunderscans book title or a free first chapter is missing at {url}")
        description = soup.select_one('.entry-content[itemprop="description"]')
        paragraphs = description.select("p") if description else []
        cover = soup.select_one("img.wp-post-image")
        return {"title": title, "author": self._detail(soup, "Author") or None,
                "chapter_1": min(free)[1],
                "cover_url": self.link(url, cover.get("src") if cover else None),
                "description": (" ".join(p.get_text(" ", strip=True) for p in paragraphs)
                                if paragraphs else
                                description.get_text(" ", strip=True) if description else None)}

    def parse_chapter(self, soup, url, count):
        if soup.select_one(".lock-title"):
            raise LockedChapterError(f"Thunderscans chapter costs coins at {url}; "
                                     "only free chapters can be downloaded.")
        content = soup.select_one("#readerarea")
        if content is None:
            raise ExtractionError(f"Thunderscans chapter text missing at {url}")
        content = deepcopy(content)
        for unwanted in content.select("script, style, iframe, form"):
            unwanted.decompose()
        if not content.get_text(strip=True):
            raise ExtractionError(f"Thunderscans chapter has no readable text at {url}")
        next_url = None
        for script in soup.find_all("script"):
            run = re.search(r"ts_reader\.run\((\{.*\})\)", script.get_text())
            if run:
                try:
                    next_url = self.link(url, json.loads(run.group(1)).get("nextUrl"))
                except ValueError:
                    pass
                break
        if next_url and not (self.is_chapter(next_url) and self._same_novel(url, next_url)):
            raise ExtractionError(f"Thunderscans next link leaves this novel: {next_url}")
        series = soup.select_one(".novel-series-link a")
        heading = soup.select_one("h1.entry-title")
        title = heading.get_text(" ", strip=True) if heading else ""
        name = series.get_text(" ", strip=True) if series else ""
        if name and title.startswith(name):
            title = title[len(name):].strip()
        return Chapter(title=title or f"Chapter {count}", html=content.decode_contents(),
                       next_url=next_url)
