#!/bin/sh
# Writes Tests/Fixtures/large.md: 50,000 lines cycling headings, paragraphs and lists.
# The output is the same on every run. The file is git-ignored; PageTests generates it when missing.
set -eu
cd "$(dirname "$0")/.."
awk 'BEGIN {
  for (n = 1; n <= 5000; n++) {
    print "## Section " n
    print ""
    print "Paragraph " n " opens the section with plain words that wrap across the content column of the page."
    print "It carries on with *emphasis*, **strong text** and `inline code` so the runs vary a little."
    print ""
    print "- First item in list " n
    print "- Second item with **bold** words"
    print "- Third item, the last one"
    print ""
    print "Closing paragraph " n "."
  }
}' > Tests/Fixtures/large.md
