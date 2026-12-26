# Section C mockup spacing

The December 21 galleries use the spacing scale in `Sources/TotalityUI/Tokens.swift`. Cards have 16 px padding, with 12 px between rows and a 44 px minimum row height. Phone screens have 16 px side insets and 16 px between cards. Titles have 24 px of space below them. Section labels sit 24 px below the preceding card and 8 px above the next one.

Light and dark phones sit side by side at 1200 px and stack at 390 px. State buttons wrap with 8 px gaps. Switching states returns the preview to the top so a previous scroll position cannot hide the title.

| Page | Changes | State tabs |
| --- | --- | ---: |
| Index | Wrapped the navigation links and sized the gallery frame to the space below the nav. | 5 destinations |
| Groups | Aligned member rows, toggles, access badges and trailing values. Removed duplicate insets from nested lists and fields. Reserved space for the status bar and constrained bottom sheets. | 22 |
| Databases | Aligned Next run and Action with the schedule row. Fit all four table columns on the phone. Wrapped board and gallery cards and moved narrow timeline tracks below their labels. | 16 |
| Ask actions | Aligned approval details and the reply preview with the enclosing card. Spaced thumbnail grids, badges and button groups. Gave the calorie count more vertical room. | 34 |
| Shared screens | Adjusted media grids, player controls, calendar cells, editor tools and undo controls. Aligned event values and tightened the outer columns of the module table. | 25 |
| Website | Adjusted article and comparison margins, card insets, heading gaps, chips and action pills. | 8 |

## Verification

Chrome exercised the five index links and all 105 state tabs at 390 and 1200 CSS pixels in both light and dark color schemes. Both preview variants rendered for each state. Browser measurements checked overflow, card padding, row heights and section-label gaps. The Rules and Gear Tracker phone layouts also received a visual check.

A source scan checked pixel values for padding, margins, gaps and corner radii. Circular controls retain their circular shape. A comparison against the previous HTML confirmed the text and state definitions were unchanged.
