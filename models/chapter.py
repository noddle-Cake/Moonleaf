from dataclasses import dataclass


@dataclass
class Chapter:
    title: str
    html: str
    next_url: str | None = None