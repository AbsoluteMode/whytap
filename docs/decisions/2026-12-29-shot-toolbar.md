# Keep Shot controls above the frozen capture

The full-screen canvas takes focus when the user adjusts the selection.
AppKit can report a covered window as visible. Hiding a panel can also
detach it from its parent, as seen when undoing the first selection.
Reattach each panel when it returns. Keep both bars one level
above the canvas and bring them forward on layout without making them key.
Hover hints and the color picker still need to appear above the controls.

An outside press begins a potential replacement. A click, a drag along
one axis or a corner crossing onto the opposite edge can leave a crop below
the two-point minimum. Discard that change before saving an undo step so
the last usable crop, toolbar and redo history survive. Undoing the first
selection still returns to the empty canvas and hides the bars.
