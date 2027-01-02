# /// script
# requires-python = ">=3.11"
# dependencies = ["PySide6-Essentials==6.12.1"]
# ///
"""Records how the official Mumble desktop client reads some messages.

It reads them with Qt's QTextDocument. This does the same as its `Log::validHtml`
and `LogDocument`, so that our own reader can be compared with it without Qt:
https://github.com/mumble-voip/mumble/blob/master/src/mumble/Log.cpp

It leaves out what depends on the computer: Mumble's theme, and its limit on how big
a message can be on screen.

    uv run contrib/qt-message-reader/read_messages.py

Run it again after changing messages.toml.
"""

import json
import os
import tomllib
from pathlib import Path

os.environ["QT_QPA_PLATFORM"] = "offscreen"

from PySide6.QtCore import QByteArray, QUrl, qVersion
from PySide6.QtGui import (
    QGuiApplication,
    QImage,
    QTextBlockFormat,
    QTextCharFormat,
    QTextCursor,
    QTextDocument,
    QTextFormat,
)

FOLDER = Path(__file__).parents[2] / "crates/mumble-messages/tests/qt"

# `Log::allowedSchemes`
ALLOWED_SCHEMES = {
    "mumble", "http", "https", "gemini", "ftp", "clientid", "channelid", "spotify", "steam", "irc", "gg", "mailto",
    "xmpp", "skype", "rtmp", "magnet",
}


class LogDocument(QTextDocument):
    def loadResource(self, type, url):
        if type != QTextDocument.ResourceType.ImageResource.value:
            return QByteArray()
        if url.isValid() and url.scheme() == "data":
            return super().loadResource(type, url)
        return QImage(1, 1, QImage.Format.Format_Mono)


def fragments(block):
    it = block.begin()
    while not it.atEnd():
        yield it.fragment()
        it += 1


def clear_link(document, block):
    """Clears the first link that isn't allowed. Returns whether there was one."""
    for fragment in fragments(block):
        href = fragment.charFormat().anchorHref()
        url = QUrl(href)
        if href and not (url.isValid() and url.scheme() in ALLOWED_SCHEMES):
            cursor = QTextCursor(document)
            cursor.setPosition(fragment.position())
            cursor.setPosition(fragment.position() + fragment.length(), QTextCursor.MoveMode.KeepAnchor)
            cursor.setCharFormat(QTextCharFormat())
            return True
    return False


def read(html):
    document = LogDocument()
    document.documentLayout()  # so that it loads images
    document.setHtml(html)

    lines = []
    block = document.begin()
    while block.isValid():
        while clear_link(document, block):
            pass
        lines += read_block(document, block)
        block = block.next()
    return lines


def read_block(document, block):
    lines = [[]]
    if block.textList():
        text_list = block.textList()
        item = text_list.itemText(block)
        # Qt gives "." for bullets, whatever their shape.
        lines[-1].append({"item": "•" if item == "." else item, "indent": text_list.format().indent()})
    for fragment in fragments(block):
        format = fragment.charFormat()
        link = format.anchorHref() or None
        if format.isImageFormat():
            image = is_shown(document, format.toImageFormat().name())
            piece = {"image": "shown" if image else "hidden"}
            # Images that are next to each other and the same are one fragment.
            lines[-1] += [piece | ({"link": link} if link else {})] * fragment.length()
            continue
        for i, text in enumerate(fragment.text().split("\u2028")):  # `<br>`
            if i > 0:
                lines.append([])
            if text:
                add_text(lines[-1], text, link)
    if block.blockFormat().hasProperty(QTextFormat.Property.BlockTrailingHorizontalRulerWidth):
        lines[-1].append({"rule": True})
    return lines


def add_text(line, text, link):
    # Fragments also end where the style changes, which we don't compare.
    last = line[-1] if line else None
    if last and "text" in last and last.get("link") == link:
        last["text"] += text
    else:
        line.append({"text": text} | ({"link": link} if link else {}))


def is_shown(document, name):
    """Whether it's a picture, and not just a stand-in for one."""
    url = QUrl(name)
    if url.scheme() != "data":
        return False
    data = document.resource(QTextDocument.ResourceType.ImageResource.value, url)
    # Qt replaces the file with the picture once it has drawn it.
    image = QImage.fromData(data) if isinstance(data, QByteArray) else data
    return image is not None and not image.isNull()


def main():
    app = QGuiApplication([])
    messages = tomllib.loads((FOLDER / "messages.toml").read_text("utf-8"))["message"]
    recorded = {
        "qt_version": qVersion(),
        "messages": [{"name": m["name"], "html": m["html"], "lines": read(m["html"])} for m in messages],
    }
    text = json.dumps(recorded, indent=2, ensure_ascii=True)
    (FOLDER / "recorded.json").write_text(text + "\n", "utf-8", newline="\n")


main()
