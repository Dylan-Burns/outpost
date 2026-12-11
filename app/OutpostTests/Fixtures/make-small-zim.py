"""Writes small.zim, the archive the app's library tests read: three short
pages and a full-text index. Run it again only to change the fixture:

    python3 -m venv /tmp/zim && /tmp/zim/bin/pip install libzim
    /tmp/zim/bin/python make-small-zim.py
"""
import pathlib
from libzim.writer import Creator, Hint, Item, StringProvider


class Page(Item):
    def __init__(self, path, title, body):
        super().__init__()
        self.path, self.title, self.body = path, title, body

    def get_path(self):
        return self.path

    def get_title(self):
        return self.title

    def get_mimetype(self):
        return "text/html"

    def get_contentprovider(self):
        html = f"<!doctype html><html><head><meta charset=utf-8><title>{self.title}</title></head><body><h1>{self.title}</h1><p>{self.body}</p></body></html>"
        return StringProvider(html)

    def get_hints(self):
        return {Hint.FRONT_ARTICLE: True}


PAGES = [
    ("Water", "Water", "Boil water for one minute to make it safe to drink. Chlorine tablets also work."),
    ("Fire", "Fire", "Keep a fire small, and never leave it alone."),
    ("Knots", "Knots", "A bowline makes a loop that does not slip."),
]

out = pathlib.Path(__file__).with_name("small.zim")
out.unlink(missing_ok=True)
with Creator(str(out)).config_indexing(True, "eng") as c:
    c.set_mainpath("Water")
    for key, value in {"Name": "outpost_test_small", "Title": "Outpost test archive", "Language": "eng",
                       "Creator": "Outpost", "Publisher": "Outpost", "Date": "2026-12-10",
                       "Description": "Three pages for the app's tests", "Flavour": "test"}.items():
        c.add_metadata(key, value)
    for path, title, body in PAGES:
        c.add_item(Page(path, title, body))
print(out, out.stat().st_size, "bytes")
