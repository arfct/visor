#!/usr/bin/env python3
"""Writes Visor's Sparkle appcast, which holds one item: the newest build.

  appcast.py write FILE --build 26.1206.1900 --version 0.1 --url URL --length N --signature SIG
                        --minimum-system 26.0 --notes NOTES.md [--date RFC-822]

Sparkle compares sparkle:version, the build number, against the running copy's
CFBundleVersion and offers the item when it is higher. Its update window shows
the notes, rendered from Markdown.
"""
import argparse
import email.utils
from xml.sax.saxutils import escape, quoteattr

SPARKLE = "http://www.andymatuschak.org/xml-namespaces/sparkle"


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    commands = parser.add_subparsers(dest="command", required=True)
    write = commands.add_parser("write")
    write.add_argument("file")
    for name in ("build", "version", "url", "length", "signature", "minimum-system", "notes"):
        write.add_argument(f"--{name}", required=True)
    write.add_argument("--date", default=email.utils.formatdate(localtime=True))
    a = parser.parse_args()
    with open(a.notes, encoding="utf-8") as file:
        notes = file.read().strip()
    if not notes:
        parser.error(f"{a.notes} is empty")

    lines = [
        '<?xml version="1.0" encoding="utf-8" standalone="yes"?>',
        f'<rss xmlns:sparkle="{SPARKLE}" version="2.0">',
        "    <channel>",
        "        <title>Visor</title>",
        "        <item>",
        f"            <title>{escape(a.version)} ({escape(a.build)})</title>",
        f"            <pubDate>{escape(a.date)}</pubDate>",
        f"            <sparkle:version>{escape(a.build)}</sparkle:version>",
        f"            <sparkle:shortVersionString>{escape(a.version)}</sparkle:shortVersionString>",
        f"            <sparkle:minimumSystemVersion>{escape(a.minimum_system)}</sparkle:minimumSystemVersion>",
        f'            <description sparkle:format="markdown">{escape(notes)}</description>',
        f"            <enclosure url={quoteattr(a.url)} length={quoteattr(a.length)} "
        f'type="application/octet-stream" sparkle:edSignature={quoteattr(a.signature)}/>',
        "        </item>",
        "    </channel>",
        "</rss>",
        "",
    ]
    with open(a.file, "w", encoding="utf-8") as out:
        out.write("\n".join(lines))


if __name__ == "__main__":
    main()
