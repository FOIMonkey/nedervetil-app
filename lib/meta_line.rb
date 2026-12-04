# The gap between short facts set on one line on public pages (an authority,
# a date, a page count, two links in a breadcrumb): an em space plus a
# four-per-em space, 1.25em in all, in place of a separator character. Where
# the stylesheet makes the gap (features/_disclosures.scss), an em space and the
# ordinary space between the parts come to the same width.
module MetaLine
  GAP = "\u2003\u2005".freeze
end
