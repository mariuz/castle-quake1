#!/usr/bin/env python3
"""The text of a release: the docs/HISTORY.md entries added since the last tag.

  python3 tools/release_notes.py [--tag vX.Y.Z] [--since vA.B.C]

Prints Markdown: one paragraph for each entry (a paragraph that starts with a
bold title) that HEAD's docs/HISTORY.md has and the earlier tag's does not.
--tag is the release being made (left out of the search for the earlier tag,
which is the highest v* tag that is an ancestor of HEAD); --since names the
earlier tag itself. Prints nothing when there is no earlier tag or no new
entry, so the release keeps only GitHub's generated notes. Needs the tags and
the history (a full checkout: fetch-depth 0).
"""
import argparse
import re
import subprocess
import sys

HISTORY = 'docs/HISTORY.md'


def git(*args):
    done = subprocess.run(['git'] + list(args), capture_output=True, text=True)
    return done.stdout if done.returncode == 0 else None


def version_key(tag):
    return [int(part) for part in re.findall(r'\d+', tag)]


def earlier_tag(release):
    tags = git('tag', '--list', 'v*', '--merged', 'HEAD')
    if not tags:
        return None
    names = [tag for tag in tags.split() if tag != release and version_key(tag)]
    return max(names, key=version_key) if names else None


def entries(text):
    """The paragraphs that start with a bold title, by title."""
    found = {}
    for block in re.split(r'\n\s*\n', text or ''):
        block = block.strip()
        match = re.match(r'\*\*(.+?)\*\*', block)
        if match:
            found[match.group(1)] = block
    return found


def notes(since, new_text):
    old = entries(git('show', '%s:%s' % (since, HISTORY)))
    return [block for title, block in entries(new_text).items() if old.get(title) != block]


def main():
    parser = argparse.ArgumentParser(description=__doc__.split('\n')[0])
    parser.add_argument('--tag', default='')
    parser.add_argument('--since', default='')
    options = parser.parse_args()
    since = options.since or earlier_tag(options.tag)
    if not since:
        print('release_notes: no earlier tag', file=sys.stderr)
        return 0
    with open(HISTORY, encoding='utf-8') as source:
        blocks = notes(since, source.read())
    print('release_notes: %d entries since %s' % (len(blocks), since), file=sys.stderr)
    if blocks:
        print('## What is new since %s\n' % since)
        print('\n\n'.join(blocks))
    return 0


if __name__ == '__main__':
    sys.exit(main())
