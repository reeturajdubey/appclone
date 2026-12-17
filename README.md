# <img src="docs/images/icon.svg" width="44" align="top" alt=""> AppClone

![Two windows of the same chat app open at once: one signed in as you@home, and its clone, with a W badge on its icon, signed in as you@work](docs/images/banner.svg)

Run a second, fully independent copy of your Mac apps, each with its own account.

[![Watch the 40-second demo: making a second copy of Claude](docs/images/demo-poster.jpg)](docs/demo.mp4)

*Click the picture to watch: 40 seconds, with music.*

Claude Desktop, ChatGPT, Cursor and similar apps allow one signed-in account per macOS user. If you have a personal account and a work account, you end up logging out and back in, and you lose local state each time. AppClone makes a real second copy of the app so both accounts can stay signed in side by side.

> **Status: early.** Claude Desktop works, signed in to a second account. Cursor, VS Code and ChatGPT clones run with their own data, but signing in to them hasn't been tested.

## Install

You need macOS 13 or later and Apple's free Command Line Tools (`xcode-select --install`). AppClone is built on your own Mac, so there's nothing to unblock in System Settings, and it doesn't need `sudo`.

### With Homebrew

```
brew install reeturajdubey/tap/appclone
```

This installs the `appclone` command. To update, run `brew upgrade appclone`, quit your clones, then run `appclone refresh --all`. To uninstall, run `brew uninstall appclone`.

### From source

Use this if you want the windowed app too, or don't use Homebrew. Pick one way or the other, not both.

```
git clone https://github.com/reeturajdubey/appclone.git
cd appclone
./install.sh
```

That installs the `appclone` command in `~/.local/bin`. The script tells you if that folder isn't in your `PATH`. For the windowed app as well, run `./install.sh --with-app`.

To update, run `git pull`, `./install.sh` again and then `appclone refresh --all`. To uninstall, run `./uninstall.sh`.

Either way, uninstalling leaves your clones and their data alone. Remove those first with `appclone remove` if you don't want them.

## What you get

```
appclone create claude --name "Claude Work" --badge W
appclone launch claude-work
```

- A real app in `~/Applications` that shows up in Spotlight, Launchpad, the Dock and Cmd-Tab.
- Your own name and icon. The default icon is the original with a small coloured badge.
- A separate profile: its own login, settings, MCP config, extensions and skills. `~/.gitconfig` and `~/.ssh` are linked in and terminals run your own shell startup files, so git and command-line tools work as usual.
- Runs at the same time as the original app, signed in to a different account.

## Commands

| Command | What it does |
|---|---|
| `appclone templates` | List supported apps and whether they're installed |
| `appclone create <app>` | Create a clone. Optional: `--name`, `--slug`, `--badge`, `--badge-color`, `--icon`, `--dock`, `--source` |
| `appclone list` | List clones, their versions, and whether they're running or stale |
| `appclone launch <slug>` | Start a clone (or open it like any other app) |
| `appclone doctor [slug]` | Check the signature, data folder, version and link handling |
| `appclone remove <slug>` | Show what will go, ask, then move the clone and its data to the Trash (`--keep-data` keeps the data) |
| `appclone login <slug>` | Sign in on the clone: the browser's redirect goes to it until you press Return |
| `appclone refresh <slug>` or `--all` | Bring a clone up to date with the original, keeping its data and sign-in |
| `appclone rename <slug> "New Name"` | Change the name macOS shows. Menus inside the app keep the old one |
| `appclone icon <slug>` | Change the badge (`--badge`, `--badge-color`) or picture (`--icon`), or `--reset` |
| `appclone dock add\|remove <slug>` | Pin or unpin a clone. This restarts the Dock |
| `appclone doctor <slug> --leaks` | Search the clone's logs for folders outside its own |
| `appclone shell <slug>` | Print a shell function that runs `codex` with the clone's settings, or `claude` with a separate profile for that clone |

## The app

![AppClone's New Clone screens: choosing which app to clone, then setting the clone's name, badge and colour](docs/images/app.png)

Prefer clicking? `./install.sh --with-app`, from the source folder, puts AppClone in `~/Applications`. It creates, opens, signs in to, refreshes and removes clones. Its menu-bar item shows which ones need a refresh, for as long as AppClone is open. Renaming, changing an icon and `doctor` are only in the command-line tool.

## How it works

1. Copy the app using an APFS clone, which uses almost no extra disk.
2. Give the copy its own bundle ID, name and icon so macOS sees a separate app.
3. Give it its own product name, so it gets its own encryption key in your keychain.
4. Add a tiny launcher that starts the real app with a separate home folder and data folder. It also hands link types such as `claude://` back to the original, because the app claims them on every launch.
5. Re-sign the copy ad hoc, since the changes invalidate the vendor signature.

The details, and what was measured, are in [`docs/isolation.md`](docs/isolation.md).

## Signing in to a clone

Some apps finish signing in with a link such as `claude://`, which your browser hands to one app only. That stays the original, so run `appclone login <slug>` first and then sign in. It makes no difference which browser you use. Cursor doesn't need this.

## Supported apps

| App | Approach | Status |
|---|---|---|
| Claude Desktop | Separate home and data folders | Works |
| Cursor, VS Code | Same | Runs separately; sign-in not tested |
| ChatGPT Desktop | Same | Runs separately; sign-in not tested |
| Other Electron apps | `appclone create generic-electron --source /Applications/Foo.app` | Tried with Obsidian and Notion; check yours with `doctor --leaks` |

## Known limits

- macOS only (Apple Silicon and Intel), no App Store or sandboxed apps.
- Clones aren't meant to update themselves. Quit the clone and run `appclone refresh` after the original updates.
- After some updates macOS asks once for access to the clone's keychain item. `refresh` tells you when. Choose Always Allow, or the clone is signed out.
- After updating AppClone itself, run `appclone refresh --all`. `doctor` says which clones need it.
- `rename` and `icon` rebuild the clone, so they also bring it up to date.
- During `appclone login`, links meant for the original app open in the clone too.
- Some apps write a little state outside their data folder. `appclone doctor <slug> --leaks` reports what their logs mention, which isn't everything.
- ChatGPT clones share one keychain item, so don't delete it while you still have one. macOS may ask about it if the clones are different versions.
- Cursor and VS Code clones also get a link in `~/.appclone`, because they need a short path. `remove` deletes it.
- Company-managed Macs may block re-signed apps, and your company may not allow them. Ask first.

## Privacy

AppClone itself makes no network calls (building it downloads one Apple library), collects no telemetry, and never reads or copies credentials. It copies apps you already have installed and nothing else.

AppClone isn't affiliated with Anthropic, OpenAI, Anysphere, Microsoft or any other app maker. Check that an app's terms allow what you use a clone for.

## Development

Tested only on macOS 26 with Apple Silicon. Don't run the tests from `/tmp`: macOS never sends links to apps there, so the link tests fail.

```
swift build -c release
.build/release/appclone templates
./scripts/test.sh
```

## License

[MIT](LICENSE)
