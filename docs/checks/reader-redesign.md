# Reader · December 19

Scope follows the approved December 16 Reader canvas and December 18 decisions recorded in reader-redesign-mockup. Pass when Library and Folder share the same header, one shelf and glass list, Search groups results, Add contains the existing actions, the reading play button opens the shared player, and writing keeps one command bar. Test navigation and access separately from display. Home tile excluded.

- **Necessary** ReaderFolderView.swift:14–18,518–578. Replace the separate recent-only landing screen, list/grid switch and Drive section with Library filters All, Books, Docs, Articles, Shared and Drive, plus Journal and Shared shortcuts. Keep folders local to their parent and exclude Drive and Shared from vault filters.
- **Necessary** ReaderFolderView.swift:103,465. Keep the same import, creation and Drive permission actions together. Group search by type without losing uncategorized files or Journal routing.
- **Necessary** ReaderItemView.swift:52,65 and BookPages.swift:505,625. Move Listen out of the reading menu. Place the Listen play button in BookPagesReader's existing pageBar on EPUB books (avoiding double bottom insets) and in ReaderItemView's bottom inset for PDFs, plain files, and read-along notes; open one expanded player sheet (`ListenBar` + shared `ListenSleepTimer`) without restarting playback.
- **Necessary** ReaderFolderView.swift:361,401,438 and SharedDocViews.swift:98. Drop tutorial subtitles on empty Library, Search, and Shared states per `no-mockup-captions`, and use `ReaderMessage` when Shared is unavailable.
- **Unnecessary: disregard** Changing ReaderHomeTile.swift, adding a folder view switch or duplicating Drive in All conflicts with the recorded decisions.

The public URL returned only a generic Claude Artifact shell. The browser host was unavailable. Use only documented layout decisions and current glass components. Exact visual comparison and unrecorded detail remain pending.
