# Contributing to Slashpad

Thanks for helping out! Bug reports, ideas, translations and code are all welcome.

## Reporting bugs and requesting features

Open an [issue](https://github.com/Ohjackson/Slashpad/issues/new/choose) using one of the templates. For bugs, include your macOS version, your Ollama version and model, and steps to reproduce.

## Making a change

1. Fork the repository and create a branch from `main`.
2. Make your change (see the guidelines below).
3. Build and try it without touching your own conversations:

   ```bash
   swift build -c release
   SLASHPAD_DATA_DIR=/tmp/slashpad-dev ./.build/release/Slashpad
   ```

   `SLASHPAD_DATA_DIR` gives a development build its own files, preferences and Keychain items, so it can run next to an installed copy. Quit the installed app first if you want to test the global shortcut (<kbd>⌘</kbd> <kbd>/</kbd>), since only one app can own it.

4. Run `swift test`. The tests use a stand-in for Ollama; with Ollama running, `SLASHPAD_OLLAMA_TEST=1 swift test --filter OllamaLiveTests` checks the real thing.
5. To try the real app bundle (icon, login item, settings), run `./scripts/build-app.sh --install`.
6. Open a pull request against `main` and fill in the template.

## Guidelines

- **No dependencies.** Slashpad is SwiftUI, AppKit and the system frameworks only.
- **No warnings.** `swift build -c release` should finish cleanly.
- **Local models only.** Conversations go to Ollama on this Mac and nowhere else, except the arguments of a tool call to a server the user connected.
- **Ask before acting.** A tool runs unasked only when its server marks it read-only or the user chose to always allow it. Changes must keep that.
- **Never lose conversations.** Changes to saving or to `conversations.json` must stay backward compatible and crash-safe; see `DurableStore.swift`.
- **Input sources.** Shortcuts are matched by key code so they work with non-Latin keyboards such as Korean, and <kbd>Return</kbd> while an input method is composing must not send. Keep new shortcuts key-code based.
- **UI text.** Write interface text in English with `String(localized:)` and add the Korean line to `Resources/ko.lproj/Localizable.strings` (a test checks that none is missing). To add a language, add `Resources/<code>.lproj/Localizable.strings` and list the code under `CFBundleLocalizations` in `scripts/build-app.sh`.
- **Icon.** Edit `scripts/make-icon.swift` and run `swift scripts/make-icon.swift` rather than editing the generated files.

## License

By contributing, you agree that your contributions will be licensed under the [MIT License](LICENSE).
