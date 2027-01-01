# Keep Costs details inside Settings

With Stage Manager enabled, detaching a popover while it was still fading
out caused a pair of transitions about half a second apart. The app behind
Settings moved during the transitions. The Settings window stayed visible,
so measuring its frame alone missed the problem.

The table now hosts the model detail in an overlay. It keeps the existing
row and keyboard ownership rules, opens clear of the pointer, and gives
the table the original wheel gesture while the pointer is over a short list.
A longer list keeps its own scrolling when the pointer moves into it.
During table scrolling, geometry updates only record the new row positions.
After the last momentum event the controller checks the pointer again.

The calendar needs native picker focus and outside-click dismissal. It uses
the non-animated picker host and applies the date after dismissal.

Check with Stage Manager on and another app behind Settings. Open Costs,
select a custom date, hover a feature, and scroll through several rows.
The app behind Settings should stay still. The card should return beside
the row at rest. Check a long list, Tab navigation, and Escape separately.
