# GodsView design

GodsView is dark only. Its look follows the dark theme of the Codex desktop app: calm greys, white text at a few strengths, and colour only where it means something. The original values, drawn as live pieces, are in [taste/codex/index.html](taste/codex/index.html).

Colours live in `Ink` (`Sources/GodsView/ui/Theme.swift`), diff colours and sizes in `CodeTheme` (`Sources/GodsView/review/diff/CodeTheme.swift`), and corner sizes in `Radius` (`Sources/GodsView/ui/Controls.swift`). Use those names instead of new values.

## Surfaces

| Token | Value | Use |
| --- | --- | --- |
| `Ink.ground` | `#0D0D0D` | The window behind the panel. Codex uses pure black; this is slightly lifted |
| `Ink.detail` | `#181818` | The rounded panel people read in |
| `Ink.rail` | `#131313` | Side columns inside the panel |
| `Ink.floating` | `#212121` | Menus and palettes |
| `Ink.line`, `Ink.stroke` | white 8% | Dividers and borders, 1 pt |
| `Ink.field` | white 5% | Inputs and quiet buttons |
| `Ink.selection` | white 8% | The selected row |

## Text and signals

| Token | Value | Use |
| --- | --- | --- |
| `Ink.text` | `#EDEDED` | Titles and rows |
| `Ink.prose` | `#DFDFDF` | Long text |
| `Ink.dim` | `#AFAFAF` | Second-level text |
| `Ink.faint` | `#8F8F8F` | Captions |
| `Ink.blue` | `#339CFF` | Links, focus and the chosen item |
| `Ink.green` / `Ink.red` | `#40C977` / `#FF6764` | Added / removed, open / failed |
| `Ink.purple` / `Ink.amber` | `#AD7BF9` / `#FF8549` | Merged / needs attention |

## Rules

- The main button is white with dark text. Use one per area; other buttons are quiet grey.
- Use regular and medium weights. Only headings inside GitHub Markdown go bolder.
- Interface text uses the system font. Code, branch names and commit IDs use the system monospaced font.
- Corners: 6 chips, 8 controls, 12 cards, 16 panels.
- Diff rows carry a 12% tint; the changed words inside them carry 30%.
- No gradients, and no colour used only as decoration.
