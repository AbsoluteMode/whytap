# Measure Drop underlines across soft wraps and scrolling

Prefer Accessibility positions for individual characters. In a Chromium
editor those positions can all be zero, and one reported line can span
an entire paragraph. The paragraph frame gives the available width. The
static text frame gives the widest row, sometimes including a space after
the last visible word. Using that space to widen every letter can move
a whole word across a wrap and shift all following rows.

Fit Core Text to both frames. Try relative tracking and common browser
zoom factors when the measured line spacing supports them. Scaling a
typeface preserves its optical size. Enlarging the system font can
change its advances. AX rounds the scaled paragraph out to a whole point,
so restore its CSS pixel boundary before wrapping. Keep the font fixed
for a continuation of the same paragraph. If the first word wraps onto
a fresh row, the new frame can disambiguate the prior tracking estimate.
A leading separator counts for layout and edit offsets. Only visible
letters contribute to the underline mask and the Silk transition.

A zoomed web font and a larger system font can agree on every wrap
and still put a changed word a few points apart. For a complete paragraph
without reported styling, Silk can refine the word offsets separately.
The scaled face must fit the measured height better, reproduce each
break and match the enclosing width with hanging spaces. When the same
point size without zoom also fits, keep the existing offsets. This
preserves the full underlines and uses no further Accessibility reads.

If the first paste already scrolls, a clipped paragraph can look like
a shorter paragraph with a smaller font. Check the blank paragraph's
advance before paste, lay out the whole text and anchor it at the
unclipped edge. The overlay still clips to the editor.

When a few characters have been typed since a measured Drop, check the
same editor, paragraph, end offsets and surviving frame. Measure only
the gap of at most 32 UTF-16 units locally. A line break or a changed
wrap invalidates the offset. Keep only the resulting dimensions.
These measurements never authorize an edit, change a selection or
send additional text to a model.

Frame fitting remains an estimate when a host omits character bounds.
The synthetic reference uses per-character DOM ranges in an isolated
Electron editor. It needs no screen capture or changes to host settings.

## 2026-12-24 · Appending to the verified draft

An append during Edit rebinds the whole paragraph. The widest line can
change, so two sets of metrics may fit the new frames and place the
added words on different rows. Try the earlier font and spacing first
when the editor, length and paragraph dimensions agree. Fit the full
draft again without carrying over the old insertion offset.

In a Chromium 159 reference, system-ui at 15 and 16 px both gave 18 px
of ink after rounding ascent and descent separately. The line advance
helps rank these sizes. Check relative tracking before switching sizes.
If a hanging space extends past the paragraph edge, the visible word
can fit within one browser layout unit (1/64 px) of the boundary.

## 2026-12-24 · Five rows at reduced zoom

In a Chromium 159 reference, system-ui at 14 px with a 20 px line
advance and 80% zoom gives a 16 pt advance. A small positive letter
spacing of 0.0025 em adds 0.028 pt per character. Over a long row the
difference can move an entire word. A native font with a different
spacing can then fit the same enclosing rectangle with different
wraps, leaving too many words on the last line.

Try this relative spacing for reduced fonts before the absolute steps.
Keep the existing priority for reported spacing, direct character
bounds and the previous paragraph fit. Compare the individual rows
against DOM ranges. A matching overall width cannot verify a wrap.
