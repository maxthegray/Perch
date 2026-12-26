#!/usr/bin/env python3
"""The update feed, appcast.xml: one release for everyone, plus at most one beta.

    appcast.py build <version>     # the build number for a version
    appcast.py check <version>     # refuse a version older than what is out
    appcast.py publish <version> --url … --signature … --date … --notes …

A beta is an item in the "beta" channel. Everyone else's Perch, including every version
from before there were beta testers, skips it.
"""

import argparse
import pathlib
import re
import sys

FEED = pathlib.Path(__file__).resolve().parent.parent / "appcast.xml"
VERSION = re.compile(r"([0-9]+)\.([0-9]{1,2})\.([0-9]{1,3})(?:-beta\.([1-9]))?")
BETA_CHANNEL = "      <sparkle:channel>beta</sparkle:channel>\n"


def build_number(version):
    match = VERSION.fullmatch(version)
    if not match:
        sys.exit(f"error: {version} is not MAJOR.MINOR.PATCH or MAJOR.MINOR.PATCH-beta.N (N is 1 to 9)")
    major, minor, patch, beta = (int(part or 0) for part in match.groups())
    release = major * 1_000_000 + minor * 10_000 + patch * 10
    # Releases end in 0, which leaves the nine numbers before each one for its betas.
    return release - 10 + beta if beta else release


def read_items(feed):
    """The feed's items as they are written, with their build numbers."""
    if not feed.exists():
        return []
    items = re.findall(r"    <item>\n.*?    </item>\n", feed.read_text(), re.DOTALL)
    return [(int(re.search(r"<sparkle:version>(\d+)<", item)[1]), item) for item in items]


def is_beta(item):
    return BETA_CHANNEL in item


def refuse_older(version, items):
    build = build_number(version)
    for published, item in items:
        if published > build and (not is_beta(item) or "-beta." in version):
            name = re.search(r"<sparkle:shortVersionString>(.*?)<", item)[1]
            sys.exit(f"error: {version} is older than {name}, which is already out")


def publish(arguments):
    version, build = arguments.version, build_number(arguments.version)
    items = read_items(arguments.feed)
    refuse_older(version, items)

    beta = "-beta." in version
    new = f"""    <item>
      <title>Version {version}</title>
{BETA_CHANNEL if beta else ""}      <description><![CDATA[
{arguments.notes}
      ]]></description>
      <sparkle:fullReleaseNotesLink>https://github.com/maxthegray/Perch/releases</sparkle:fullReleaseNotesLink>
      <pubDate>{arguments.date}</pubDate>
      <sparkle:version>{build}</sparkle:version>
      <sparkle:shortVersionString>{version}</sparkle:shortVersionString>
      <sparkle:minimumSystemVersion>14.0</sparkle:minimumSystemVersion>
      <enclosure url="{arguments.url}" {arguments.signature} type="application/octet-stream" />
    </item>
"""
    if beta:
        kept = [item for _, item in items if not is_beta(item)]
        items = kept + [new]
    else:
        kept = [item for published, item in items if is_beta(item) and published > build]
        items = [new] + kept

    link = re.search(r'<enclosure url="(.*?)"', items[0])[1]
    arguments.feed.write_text(f"""<?xml version="1.0" encoding="UTF-8"?>
<rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle">
  <channel>
    <title>Perch</title>
    <link>{link}</link>
    <description>Auto-update feed for Perch.</description>
    <language>en</language>
{"".join(items)}  </channel>
</rss>
""")


def main():
    parser = argparse.ArgumentParser(
        description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter
    )
    commands = parser.add_subparsers(dest="command", required=True)
    for name in ["build", "check", "publish"]:
        command = commands.add_parser(name)
        command.add_argument("version")
        if name != "build":
            command.add_argument("--feed", type=pathlib.Path, default=FEED)
        if name == "publish":
            for option in ["--url", "--signature", "--date", "--notes"]:
                command.add_argument(option, required=True)
    arguments = parser.parse_args()

    if arguments.command == "build":
        print(build_number(arguments.version))
    elif arguments.command == "check":
        refuse_older(arguments.version, read_items(arguments.feed))
    else:
        publish(arguments)


if __name__ == "__main__":
    main()
