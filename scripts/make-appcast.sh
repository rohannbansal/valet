#!/bin/bash
# Signs a release DMG with Valet's update key and adds it to appcast.xml (the feed Valet checks once a day).
#   SPARKLE_BIN=<folder> APPCAST=<path to appcast.xml> scripts/make-appcast.sh <Valet-X.dmg> <version> <notes.md> [build]
# <version> is the short version (0.1.1). The build number is read from the app inside the DMG (CFBundleVersion,
# what Sparkle compares). If a [build] argument is given it must agree, or the script stops.
# Needs Sparkle's `sign_update` (bin/ in Sparkle's release download) and the private key in the login keychain
# under the account "valet". Nothing secret is written anywhere.
# Required environment: SPARKLE_BIN (folder holding sign_update) and APPCAST (the appcast.xml to update: the one
# in your clone of the PUBLIC repo, never the private one). Optional: DOWNLOAD_BASE (default: the GitHub release
# for v<version>).
set -euo pipefail
dmg="${1:?usage: make-appcast.sh <dmg> <version> <notes.md> [build]}"
version="${2:?usage: make-appcast.sh <dmg> <version> <notes.md> [build]}"
notes="${3:?usage: make-appcast.sh <dmg> <version> <notes.md> [build]}"
bin="${SPARKLE_BIN:?set SPARKLE_BIN to the folder holding sign_update}"
appcast="${APPCAST:?set APPCAST to the appcast.xml in your clone of the public repo}"
base="${DOWNLOAD_BASE:-https://github.com/rohannbansal/valet/releases/download/v$version}"
[[ -f "$dmg" && -f "$notes" ]] || { echo "dmg or notes file not found" >&2; exit 2; }
[[ -x "$bin/sign_update" ]] || { echo "sign_update not found in $bin (set SPARKLE_BIN)" >&2; exit 2; }

# The build number comes from the app inside the DMG.
mnt="$(mktemp -d)"
hdiutil attach -nobrowse -readonly -mountpoint "$mnt" "$dmg" >/dev/null
build="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$mnt/Valet.app/Contents/Info.plist" 2>/dev/null || true)"
hdiutil detach "$mnt" >/dev/null || true
rmdir "$mnt" 2>/dev/null || true
[[ "$build" =~ ^[0-9]+$ ]] || { echo "could not read CFBundleVersion from Valet.app in the DMG" >&2; exit 2; }
if [[ -n "${4:-}" && "$4" != "$build" ]]; then echo "build $4 given, but the app in the DMG has build $build" >&2; exit 2; fi

# sign_update prints: sparkle:edSignature="..." length="..."
attrs="$("$bin/sign_update" --account valet "$dmg")"
url="$base/Valet-$version.dmg"
date="$(LC_ALL=C date -u +"%a, %d %b %Y %H:%M:%S +0000")"
esc() { sed -e 's/&/\&amp;/g' -e 's/</\&lt;/g' -e 's/>/\&gt;/g'; }
# Release notes: the markdown as HTML. Uses Python's markdown module when there is one, else paragraphs, headings, lists, **bold** and [links](url).
html="$(python3 -I - "$notes" <<'PY'
import sys, html
text = open(sys.argv[1], encoding="utf-8").read()
try:
    import markdown
    print(markdown.markdown(text))
except ImportError:
    import re
    def inline(t):
        t = html.escape(t)
        t = re.sub(r"\[([^\]]+)\]\(([^)\s]+)\)", r'<a href="\2">\1</a>', t)
        return re.sub(r"\*\*(.+?)\*\*", r"<strong>\1</strong>", t)
    out, in_list = [], False
    for line in text.splitlines():
        s = line.strip()
        if s.startswith(("- ", "* ")):
            if not in_list: out.append("<ul>"); in_list = True
            out.append("<li>%s</li>" % inline(s[2:]))
            continue
        if in_list: out.append("</ul>"); in_list = False
        if s.startswith("#"): out.append("<h3>%s</h3>" % inline(s.lstrip("# ")))
        elif s: out.append("<p>%s</p>" % inline(s))
    if in_list: out.append("</ul>")
    print("\n".join(out))
PY
)"
item="    <item>
      <title>Version $version</title>
      <pubDate>$date</pubDate>
      <sparkle:version>$build</sparkle:version>
      <sparkle:shortVersionString>$version</sparkle:shortVersionString>
      <sparkle:minimumSystemVersion>26.0</sparkle:minimumSystemVersion>
      <description><![CDATA[
$html
      ]]></description>
      <enclosure url=\"$url\" type=\"application/octet-stream\" $attrs/>
    </item>"

if [[ ! -f "$appcast" ]]; then
  cat > "$appcast" <<XML
<?xml version="1.0" encoding="utf-8"?>
<rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle">
  <channel>
    <title>Valet</title>
    <link>https://github.com/rohannbansal/valet</link>
    <description>Valet updates</description>
    <language>en</language>
  </channel>
</rss>
XML
fi
# Newest first: the item goes at the top of the channel, after <language>. An item for the same version is replaced.
python3 -I - "$appcast" "$version" "$item" <<'PY'
import re, sys
path, version, item = sys.argv[1:4]
x = open(path, encoding="utf-8").read()
x = re.sub(r"[ \t]*<item>(?:(?!</item>).)*?<sparkle:shortVersionString>%s</sparkle:shortVersionString>.*?</item>\n?" % re.escape(version), "", x, flags=re.S)
x = x.replace("</language>\n", "</language>\n" + item + "\n", 1)
open(path, "w", encoding="utf-8").write(x)
PY
echo "appcast updated: $appcast (version $version, build $build)"
echo "url: $url"
