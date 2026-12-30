# Settings artwork in light and dark appearances

The Settings icon set replaces the monochrome feature symbols from
[the earlier design](../../.project-docs/decisions/2026-11-25-feature-icons.md).
Each feature has a neutral shape and one accent. The Agent uses the chosen
ring with three blue bars. Its system fallback also shows a waveform.

Translate and Live subtitles share one catalog feature. They lead to
different pages in Overview, so the artwork follows the page. Tool
shortcuts use the same page mapping. Edge keeps its own tool symbols.

Whytap assembles the app bundle with shell scripts. Both scripts copy the
same PDFs. The view reads the current appearance and keeps the artwork's
colors for features. Navigation icons use template rendering so they can
follow selection, focus and hover without another set of files. Status words
and accessibility labels continue to convey meaning independently of color.
