# Vind UI

Use example.luau to load full.luau and explore the interface. Replace core.luau and full.luau together when updating the library.

Element callbacks and OnChanged listeners report failures as Callback Error notifications. See CALLBACK-HANDLER.md for coverage and validation.

The New Elements tab and its nine dedicated components have been removed from the example and library, together with CopyConfigJSON. Standard controls include toggles, checkboxes, sliders, dropdowns, text boxes and button groups.

Optional customizable startup intro: see INTRO.md. Call VindUI:ShowIntro(options):Wait() before creating the window, or leave it out entirely.

Set `ShowFullscreenButton = false` in `CreateWindow` to hide the fullscreen control. The minimize and search controls shift into the freed positions.

Ten live themes, a wider font family selector, and the selected-tab accent: see THEMES.md. Module sources and generated bundles are synchronized.

The example keeps the Assistant, Cloud, Global Chat, and Spotify dock buttons available, and creates each panel only when opened. Add your own service URLs and API key in CONFIG to connect them. Keep private configuration out of public copies.
