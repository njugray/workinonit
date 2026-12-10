#!/usr/bin/env python3
"""Generate a Sparkle 2 appcast.xml with inline styled HTML release notes from CHANGELOG.md."""

from __future__ import annotations

import argparse
import html
import re
from datetime import datetime, timezone
from email.utils import format_datetime
from pathlib import Path
from xml.sax.saxutils import escape, quoteattr


SECTION_RE = re.compile(r"^##\s+\[?([^\]]+?)\]?(?:\s*-\s*(.+?))?\s*$")
SUBHEAD_RE = re.compile(r"^###\s+(.+?)\s*$")
BULLET_RE = re.compile(r"^(\s*)[-*]\s+(.+?)\s*$")
LINK_RE = re.compile(r"\[([^\]]+)\]\((https?://[^)\s]+)\)")
LOCAL_LINK_RE = re.compile(r"\[([^\]]+)\]\(([^)\s]+)\)")
BOLD_RE = re.compile(r"\*\*(.+?)\*\*")
CODE_RE = re.compile(r"`([^`]+)`")


def parse_changelog_sections(markdown_text: str) -> list[tuple[str, str, list[str]]]:
    """Return list of (version_label, date_str, body_lines) in document order."""
    sections: list[tuple[str, str, list[str]]] = []
    current_ver: str | None = None
    current_date: str = ""
    current_lines: list[str] = []

    for raw_line in markdown_text.splitlines():
        m = SECTION_RE.match(raw_line)
        if m:
            if current_ver is not None:
                sections.append((current_ver, current_date, current_lines))
            current_ver = m.group(1).strip()
            current_date = (m.group(2) or "").strip()
            current_lines = []
        elif current_ver is not None:
            current_lines.append(raw_line)

    if current_ver is not None:
        sections.append((current_ver, current_date, current_lines))

    # Drop empty sections (e.g. empty [Unreleased])
    non_empty: list[tuple[str, str, list[str]]] = []
    for ver, date_str, lines in sections:
        meaningful = [ln for ln in lines if ln.strip() and ln.strip() != "---"]
        if meaningful:
            non_empty.append((ver, date_str, lines))
    return non_empty


def format_inline_md(text: str) -> str:
    """Convert inline markdown (**bold**, `code`, [text](url)) to safe HTML."""
    # Extract inline code spans first so inner chars aren't mangled
    code_tokens: list[str] = []

    def stash_code(match: re.Match[str]) -> str:
        idx = len(code_tokens)
        code_tokens.append(f"<code>{html.escape(match.group(1))}</code>")
        return f"\x00CODE{idx}\x00"

    text = CODE_RE.sub(stash_code, text)

    # Extract external links
    link_tokens: list[str] = []

    def stash_link(match: re.Match[str]) -> str:
        idx = len(link_tokens)
        label = html.escape(match.group(1))
        url = html.escape(match.group(2), quote=True)
        link_tokens.append(f'<a href="{url}">{label}</a>')
        return f"\x00LINK{idx}\x00"

    text = LINK_RE.sub(stash_link, text)
    # Strip relative markdown links down to plain text for Sparkle webview
    text = LOCAL_LINK_RE.sub(lambda m: m.group(1), text)

    text = html.escape(text)
    text = BOLD_RE.sub(r"<strong>\1</strong>", text)

    for idx, snippet in enumerate(link_tokens):
        text = text.replace(f"\x00LINK{idx}\x00", snippet)
    for idx, snippet in enumerate(code_tokens):
        text = text.replace(f"\x00CODE{idx}\x00", snippet)
    return text


def render_section_html(ver: str, date_str: str, lines: list[str], is_latest: bool) -> str:
    out: list[str] = []
    badge = '<span class="badge">NEW</span>' if is_latest else ""
    date_html = f'<span class="date">{html.escape(date_str)}</span>' if date_str else ""
    out.append(
        f'<section class="release">'
        f'<div class="release-header"><h2>v{html.escape(ver.lstrip("v"))}</h2>{badge}{date_html}</div>'
    )

    in_list = False
    in_sublist = False

    def close_lists() -> None:
        nonlocal in_list, in_sublist
        if in_sublist:
            out.append("</ul></li>")
            in_sublist = False
        if in_list:
            out.append("</ul>")
            in_list = False

    for line in lines:
        stripped = line.strip()
        if not stripped or stripped == "---":
            continue

        sub_m = SUBHEAD_RE.match(stripped)
        if sub_m:
            close_lists()
            out.append(f"<h3>{html.escape(sub_m.group(1))}</h3>")
            continue

        bul_m = BULLET_RE.match(line)
        if bul_m:
            indent = len(bul_m.group(1).expandtabs(2))
            content = format_inline_md(bul_m.group(2))
            if indent >= 2 and in_list:
                if not in_sublist:
                    # Convert previous closing </li> to open nested sublist
                    if out and out[-1].endswith("</li>"):
                        out[-1] = out[-1][:-5]
                    out.append('<ul class="sublist">')
                    in_sublist = True
                out.append(f"<li>{content}</li>")
            else:
                if in_sublist:
                    out.append("</ul></li>")
                    in_sublist = False
                if not in_list:
                    out.append("<ul>")
                    in_list = True
                out.append(f"<li>{content}</li>")
            continue

        close_lists()
        out.append(f"<p>{format_inline_md(stripped)}</p>")

    close_lists()
    out.append("</section>")
    return "\n".join(out)


def render_sparkle_html(
    sections: list[tuple[str, str, list[str]]],
    *,
    display_version: str,
    max_releases: int = 4,
) -> str:
    if not sections:
        return ""

    selected = sections[: max(1, max_releases)]
    rendered_blocks: list[str] = []
    for idx, (ver, date_str, lines) in enumerate(selected):
        label = display_version if (idx == 0 and ver.lower() == "unreleased") else ver
        rendered_blocks.append(render_section_html(label, date_str, lines, is_latest=(idx == 0)))

    body = "\n".join(rendered_blocks)
    return f"""<!DOCTYPE html>
<html lang="zh-CN">
<head>
<meta charset="utf-8">
<style>
  :root {{
    color-scheme: light dark;
  }}
  body {{
    margin: 0;
    padding: 14px 18px 18px;
    font-family: -apple-system, BlinkMacSystemFont, "SF Pro Text", "PingFang SC", "Helvetica Neue", sans-serif;
    font-size: 13px;
    line-height: 1.55;
    color: #1d1d1f;
    background: transparent;
  }}
  .release {{
    margin-bottom: 16px;
    padding-bottom: 14px;
    border-bottom: 1px solid rgba(128, 128, 128, 0.22);
  }}
  .release:last-child {{
    margin-bottom: 0;
    padding-bottom: 0;
    border-bottom: none;
  }}
  .release-header {{
    display: flex;
    align-items: center;
    gap: 8px;
    margin-bottom: 6px;
  }}
  h2 {{
    margin: 0;
    font-size: 15px;
    font-weight: 600;
    letter-spacing: -0.01em;
  }}
  .badge {{
    font-size: 10px;
    font-weight: 600;
    padding: 1px 6px;
    border-radius: 999px;
    background: rgba(56, 139, 253, 0.16);
    color: #0969da;
  }}
  .date {{
    margin-left: auto;
    font-size: 11px;
    color: #6e6e73;
  }}
  h3 {{
    margin: 10px 0 4px;
    font-size: 12px;
    font-weight: 600;
    color: #515154;
  }}
  ul {{
    margin: 4px 0 6px;
    padding-left: 18px;
  }}
  ul.sublist {{
    margin: 3px 0 2px;
    padding-left: 16px;
  }}
  li {{
    margin: 3px 0;
  }}
  p {{
    margin: 4px 0;
  }}
  code {{
    font-family: ui-monospace, SFMono-Regular, Menlo, monospace;
    font-size: 11.5px;
    padding: 1px 4px;
    border-radius: 4px;
    background: rgba(128, 128, 128, 0.14);
  }}
  a {{
    color: #0969da;
    text-decoration: none;
  }}
  a:hover {{
    text-decoration: underline;
  }}
  @media (prefers-color-scheme: dark) {{
    body {{
      color: #f5f5f7;
    }}
    .date {{
      color: #98989d;
    }}
    h3 {{
      color: #aeaeb2;
    }}
    .badge {{
      background: rgba(88, 166, 255, 0.22);
      color: #79c0ff;
    }}
    code {{
      background: rgba(255, 255, 255, 0.12);
    }}
    a {{
      color: #58a6ff;
    }}
  }}
</style>
</head>
<body>
{body}
</body>
</html>"""


def render_latest_markdown(sections: list[tuple[str, str, list[str]]]) -> str:
    if not sections:
        return ""
    _, _, lines = sections[0]
    cleaned = [ln for ln in lines if ln.strip() != "---"]
    return "\n".join(cleaned).strip() + "\n"


def build_appcast(
    *,
    version: str,
    build: str,
    download_url: str,
    archive_size: int,
    ed_signature: str,
    min_system_version: str,
    release_notes_url: str,
    release_notes_html: str,
    pub_date: str,
) -> str:
    notes_xml = ""
    if release_notes_html:
        safe_cdata = release_notes_html.replace("]]>", "]]]]><![CDATA[>")
        notes_xml += f"\n      <description><![CDATA[\n{safe_cdata}\n      ]]></description>"
        if release_notes_url:
            notes_xml += f"\n      <sparkle:fullReleaseNotesLink>{escape(release_notes_url)}</sparkle:fullReleaseNotesLink>"
    elif release_notes_url:
        notes_xml += f"\n      <sparkle:releaseNotesLink>{escape(release_notes_url)}</sparkle:releaseNotesLink>"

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
      <sparkle:minimumSystemVersion>{escape(min_system_version)}</sparkle:minimumSystemVersion>{notes_xml}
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
    parser.add_argument("--version", required=True, help="CFBundleShortVersionString (e.g. 0.5.0)")
    parser.add_argument("--build", required=True, help="CFBundleVersion (monotonically increasing)")
    parser.add_argument("--archive", required=True, type=Path, help="Path to the release zip archive")
    parser.add_argument("--download-url", required=True, help="Public HTTPS download URL of the archive")
    parser.add_argument("--ed-signature", required=True, help="Base64 EdDSA signature from Sparkle sign_update")
    parser.add_argument("--min-system-version", default="14.0", help="Minimum macOS version")
    parser.add_argument("--release-notes-url", default="", help="URL to full release notes page")
    parser.add_argument("--changelog", type=Path, default=None, help="Path to CHANGELOG.md for inline release notes")
    parser.add_argument("--max-releases", type=int, default=4, help="Maximum recent changelog entries to embed")
    parser.add_argument("--release-notes-md-out", type=Path, default=None, help="Optional path to write latest release Markdown")
    parser.add_argument("--output", required=True, type=Path, help="Output appcast.xml path")
    args = parser.parse_args()

    release_notes_html = ""
    if args.changelog and args.changelog.is_file():
        sections = parse_changelog_sections(args.changelog.read_text(encoding="utf-8"))
        release_notes_html = render_sparkle_html(
            sections,
            display_version=args.version,
            max_releases=args.max_releases,
        )
        if args.release_notes_md_out:
            args.release_notes_md_out.parent.mkdir(parents=True, exist_ok=True)
            args.release_notes_md_out.write_text(render_latest_markdown(sections), encoding="utf-8")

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
        release_notes_html=release_notes_html,
        pub_date=pub_date,
    )
    args.output.parent.mkdir(parents=True, exist_ok=True)
    args.output.write_text(xml, encoding="utf-8")


if __name__ == "__main__":
    main()
