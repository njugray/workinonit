#!/usr/bin/env python3
"""Generate a Sparkle 2 appcast.xml for a release archive."""

from __future__ import annotations

import argparse
from email.utils import format_datetime
from datetime import datetime, timezone
from pathlib import Path
from xml.sax.saxutils import escape, quoteattr


def build_appcast(
    *,
    version: str,
    build: str,
    download_url: str,
    archive_size: int,
    ed_signature: str,
    min_system_version: str,
    release_notes_url: str,
    pub_date: str,
) -> str:
    release_notes_xml = ""
    if release_notes_url:
        release_notes_xml = f"\n      <sparkle:releaseNotesLink>{escape(release_notes_url)}</sparkle:releaseNotesLink>"

    return f"""<?xml version="1.0" encoding="utf-8"?>
<rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle" xmlns:dc="http://purl.org/dc/elements/1.1/">
  <channel>
    <title>workin’ on it Updates</title>
    <link>https://github.com/njugray/workinonit</link>
    <description>Most recent updates for workin’ on it.</description>
    <language>en</language>
    <item>
      <title>Version {escape(version)}</title>
      <pubDate>{escape(pub_date)}</pubDate>
      <sparkle:version>{escape(build)}</sparkle:version>
      <sparkle:shortVersionString>{escape(version)}</sparkle:shortVersionString>
      <sparkle:minimumSystemVersion>{escape(min_system_version)}</sparkle:minimumSystemVersion>{release_notes_xml}
      <enclosure
        url={quoteattr(download_url)}
        length={quoteattr(str(archive_size))}
        type="application/octet-stream"
        sparkle:edSignature={quoteattr(ed_signature)}
      />
    </item>
  </channel>
</rss>
"""


def main() -> None:
    parser = argparse.ArgumentParser(description="Generate Sparkle 2 appcast.xml")
    parser.add_argument("--version", required=True, help="CFBundleShortVersionString (e.g. 0.4.0)")
    parser.add_argument("--build", required=True, help="CFBundleVersion (monotonically increasing)")
    parser.add_argument("--archive", required=True, type=Path, help="Path to the release zip archive")
    parser.add_argument("--download-url", required=True, help="Public HTTPS download URL of the archive")
    parser.add_argument("--ed-signature", required=True, help="Base64 EdDSA signature from Sparkle sign_update")
    parser.add_argument("--min-system-version", default="14.0", help="Minimum macOS version")
    parser.add_argument("--release-notes-url", default="", help="URL to release notes page")
    parser.add_argument("--output", required=True, type=Path, help="Output appcast.xml path")
    args = parser.parse_args()

    archive_size = args.archive.stat().st_size
    pub_date = format_datetime(datetime.now(timezone.utc), usegmt=True)
    xml = build_appcast(
        version=args.version,
        build=args.build,
        download_url=args.download_url,
        archive_size=archive_size,
        ed_signature=args.ed_signature.strip(),
        min_system_version=args.min_system_version,
        release_notes_url=args.release_notes_url,
        pub_date=pub_date,
    )
    args.output.parent.mkdir(parents=True, exist_ok=True)
    args.output.write_text(xml, encoding="utf-8")


if __name__ == "__main__":
    main()
