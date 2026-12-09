# Design System & Anti-AI-Slop Rules — Rillport

Load `swiftui-design-skill`, `no-ai-design-slop`, and `swiftui-liquid-glass` before building or reviewing any UI view.

## Aesthetic Direction: Native macOS Precision Utility

Rillport should feel like a first-party Apple pro utility (think Transmit, DaisyDisk, or Activity Monitor) — **not** a dark-mode web SaaS dashboard wrapped in a desktop window.

### Layout Structure (macOS Idioms)
- **Main Window:** `NavigationSplitView`
  - **Sidebar:** Transfer filters (`All`, `Downloading`, `Completed`, `Paused`, `Failed`) + File categories (`Archives`, `Disk Images`, `Documents`, `Media`).
  - **Content Area:** Native SwiftUI `Table` with sortable columns (Name, Size, Progress/Speed, ETA, Status) + multi-selection + context menu (Pause, Resume, Copy URL, Reveal in Finder, Delete).
  - **Inspector (toggleable trailing pane):** Selected download's segment map (visual block/bar per connection), live speed/ETA summary, URL & headers, and checksum.
- **Toolbar:** Standard macOS window toolbar with `+ Add URL` (`Cmd+N`), `Resume`/`Pause`, `Remove Completed`, and search field (`Cmd+F`).
- **Secondary Surfaces:**
  - `MenuBarExtra` showing active aggregate throughput and quick pause-all / add-URL.
  - `Settings` scene (`Cmd+,`) with native `TabView` (`General`, `Connections`, `Categories`, `Network`).

### Typography & Numeric Discipline
- Always apply `.monospacedDigit()` on download speeds (`MB/s`), transferred bytes (`142.8 MB / 1.20 GB`), percentages, segment ranges, and ETAs so rows never jitter horizontally.
- Use native system typography (`Font.body`, `.callout`, `.caption`) and system semantic colors (`Color.accentColor`, `.secondary`, `.green`, `.orange`, `.red`).

### Anti-AI-Slop Guardrails (Banned Patterns)
- **No generic AI card grids** replacing macOS `Table`/`List` for high-density transfer queues.
- **No decorative neon/purple gradients, fake glow cards, or unmotivated glassmorphism** outside macOS 26.5 Liquid Glass system surfaces (`glassEffect` only where Apple HIG intends floating controls/toolbars).
- **No fake placeholder telemetry** (zero hardcoded sparklines, fake speeds, or dummy peer counts).
- **No non-native window chrome** or broken keyboard navigation (support `Space` pause/resume, `Cmd+N` add URL, `Delete` remove, `Cmd+I` toggle inspector).
- **Respect Light & Dark Mode + Reduced Motion** at all times.
