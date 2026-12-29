<p align="center">
  <img src="docs/icon.png" width="128" height="128" alt="Slashpad icon">
</p>

<h1 align="center">Slashpad</h1>

<p align="center">
  A Spotlight-style panel for your local LLM on macOS. Press <kbd>⌘</kbd> <kbd>/</kbd> anywhere, ask, and get back to work.
</p>

<p align="center">
  <img alt="macOS 14+" src="https://img.shields.io/badge/macOS-14%2B-black?logo=apple">
  <img alt="Swift 5.9" src="https://img.shields.io/badge/Swift-5.9-F05138?logo=swift&logoColor=white">
  <img alt="No dependencies" src="https://img.shields.io/badge/dependencies-none-brightgreen">
  <img alt="License: MIT" src="https://img.shields.io/badge/license-MIT-blue">
</p>

<p align="center">
  <img src="docs/screenshot.png" width="620" alt="Slashpad quick panel answering a question with copyable commands">
</p>

## Why

A model running on your own Mac is great for small questions: a command you half remember, a regex, a sentence to reword. Opening a terminal or a browser tab for each one isn't. Slashpad puts [Ollama](https://ollama.com) one shortcut away, in a floating panel that appears over whatever you're doing. When a question turns into a longer conversation, open the same one in a regular chat window. No account, no cloud.

## Features

- **Global shortcut.** <kbd>⌘</kbd> <kbd>/</kbd> toggles the quick panel without switching apps. You can choose another shortcut in Settings.
- **Newest answer first.** The input stays at the top and the latest answer sits right below it, so the panel starts small and grows downwards.
- **Desktop window.** A regular chat window with your conversations, search, image attachments (for models that can see) and a model picker. Both windows share the same conversations.
- **A prompt per conversation.** Every conversation follows the system prompt from Settings until you give it one of its own.
- **Local only.** Slashpad talks to Ollama on `127.0.0.1:11434`. Nothing you type leaves your Mac, unless you connect an MCP server and one of its tools is used.
- **MCP tools (optional).** Connect remote or local [MCP](https://modelcontextprotocol.io) servers. A tool that can change something asks before it runs. See [MCP servers](#mcp-servers).
- **Context at a glance.** A small gauge shows how full the context window is. When it runs out, continue in a new conversation that starts from a summary.
- **Readable answers.** Markdown with headings, lists, tables and code blocks that copy in one click.
- **Quick to answer.** The model starts loading when you open the panel and stays in memory for 15 minutes. The menu bar icon can unload it sooner.
- **Survives crashes and power loss.** Conversations are written with `F_FULLFSYNC` and an atomic rename.
- **Works with Korean input.** <kbd>Return</kbd> while a syllable is being composed finishes it instead of sending, and shortcuts work in any input source.
- **Tiny.** One Swift package, no dependencies.

<p align="center">
  <img src="docs/desktop.png" width="760" alt="Slashpad desktop window with the conversation list and model picker">
</p>

## Install

Requires macOS 14 or later and [Ollama](https://ollama.com) with at least one model. Slashpad looks for `gemma4:26b-a4b-it-qat` first and otherwise uses a model you have installed; pick another in **Settings → Model**. MCP tools need a model that supports tool calling.

You need the Xcode Command Line Tools (`xcode-select --install`).

```bash
git clone https://github.com/Ohjackson/Slashpad.git
cd Slashpad
./scripts/build-app.sh --install   # builds and installs to /Applications
./scripts/make-dmg.sh              # or: builds build.noindex/Slashpad-<version>.dmg
```

Look for the slash icon in the menu bar, then press <kbd>⌘</kbd> <kbd>/</kbd>.

To start Slashpad at login, turn on **Launch at login** in Settings or in the menu bar icon's menu.

> [!NOTE]
> Many editors use <kbd>⌘</kbd> <kbd>/</kbd> to comment out a line. While Slashpad is running it takes the shortcut first, so choose another one in **Settings → General** if you need it.

## Usage

| Shortcut | Action |
| --- | --- |
| <kbd>⌘</kbd> <kbd>/</kbd> | Show / hide the quick panel (works everywhere) |
| <kbd>Return</kbd> | Send |
| <kbd>⇧</kbd> <kbd>Return</kbd> | New line |
| <kbd>⌘</kbd> <kbd>T</kbd> | New conversation (<kbd>⌘</kbd> <kbd>N</kbd> works too in the desktop window) |
| <kbd>⌘</kbd> <kbd>⇧</kbd> <kbd>C</kbd> | Copy the last answer |
| <kbd>⌘</kbd> <kbd>,</kbd> | Settings |
| <kbd>⌘</kbd> <kbd>W</kbd> | Close the panel or window |
| <kbd>Esc</kbd> | Stop the answer; in the quick panel, close it when nothing is running |

In the quick panel's top bar, click the conversation's name to switch to another one, the gauge for context details, and the window icon to continue in the desktop window.

> [!NOTE]
> The interface follows your Mac's language: English or Korean. To pick one for Slashpad alone, use **System Settings → General → Language & Region → Applications**. Translations into other languages are very welcome (see [CONTRIBUTING](CONTRIBUTING.md)).

## MCP servers

Add servers in **Settings → MCP**:

| Type | What to enter | How it connects |
| --- | --- | --- |
| URL | `https://example.com/mcp` | Streamable HTTP. If the server asks for sign-in, your browser opens its login page (OAuth with PKCE). Sign-ins are kept in your Keychain. |
| Local command | `npx -y some-mcp-server` | Runs the command in your login shell and talks to it over standard input and output. It ends when Slashpad quits. |

A local command runs with your user's permissions, so add only servers you trust. It sees the `PATH` from `.zprofile`, not one set only in `.zshrc`.

<p align="center">
  <img src="docs/tool-approval.png" width="620" alt="Slashpad asking before it runs a tool, with the tool's arguments">
</p>

Tools that a server marks read-only (`readOnlyHint`) run without asking. Every other tool shows its arguments first, and you can allow it once, always allow it, or deny it. The mark comes from the server itself, which is one more reason to connect only servers you trust. Tools you always allow are listed in **Settings → MCP**, where you can take that back.

The **MCP** button in the desktop window's message box turns servers on and off for your chats.

## Where your conversations live

```
~/Library/Application Support/Slashpad/conversations.json
```

Settings are stored in `UserDefaults` under `dev.micheal.Slashpad`. If the file is ever unreadable, Slashpad moves it aside as `conversations.corrupt-<timestamp>.json` instead of overwriting it.

## Development

```bash
swift build -c release
SLASHPAD_DATA_DIR=/tmp/slashpad-dev ./.build/release/Slashpad
```

`SLASHPAD_DATA_DIR` keeps a development build's files, preferences and Keychain items apart, so it can run next to your installed copy without touching your real conversations.

`swift test` runs the unit tests with a stand-in for Ollama. To test against the real one:

```bash
SLASHPAD_OLLAMA_TEST=1 swift test --filter OllamaLiveTests
```

| Path | Purpose |
| --- | --- |
| `Sources/Slashpad/AppDelegate.swift` | Startup, global shortcut, main menu, saving on quit |
| `Sources/Slashpad/QuickPanel.swift`, `QuickView.swift` | The quick panel |
| `Sources/Slashpad/DesktopWindow.swift`, `DesktopView.swift` | The desktop window |
| `Sources/Slashpad/ChatViews.swift`, `ChatInput.swift`, `MarkdownView.swift` | Views both windows share |
| `Sources/Slashpad/ChatEngine.swift` | Streaming answers, tool rounds and approvals |
| `Sources/Slashpad/OllamaClient.swift`, `ModelCenter.swift` | Ollama's API and the installed and loaded models |
| `Sources/Slashpad/ChatStore.swift`, `DurableStore.swift` | Conversations and crash-safe file writes |
| `Sources/Slashpad/MCPManager.swift` | Connected servers and their tools |
| `Sources/Slashpad/MCPHTTP.swift`, `MCPStdio.swift` | Remote servers with sign-in, and local ones |
| `Sources/Slashpad/SettingsView.swift`, `MenuBar.swift` | Settings and the menu bar icon |
| `scripts/build-app.sh` | Builds the `.app` bundle; `--install` copies it to `/Applications` |
| `scripts/make-dmg.sh` | Builds a drag-to-install `.dmg` for releases |
| `scripts/make-icon.swift` | Regenerates `Resources/AppIcon.icns` and `docs/icon.png` |

## Contributing

Issues and pull requests are welcome. See [CONTRIBUTING.md](CONTRIBUTING.md) for how to build, test safely, and send a change.

## License

[MIT](LICENSE) © Jaehyun Ahn
