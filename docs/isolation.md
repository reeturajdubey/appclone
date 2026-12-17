# How clones are kept separate

What AppClone changes, why, and what was measured. Tested in December 2026 on macOS 26.6.2, Apple Silicon.

## What a clone needs

1. **A copy** made with APFS cloning, so it uses almost no extra disk.
2. **Its own bundle ID, name and icon.** The Electron helper apps must be renamed to match, or the app stops with "Unable to find helper app".
3. **Its own product name.** Electron encrypts saved logins with a keychain item called `<product name> Safe Storage`. With the vendor's name, a clone would ask for the original's key.
4. **A launcher** in place of the main executable. It points `HOME` and `CFFIXED_USER_HOME` at the clone's own home folder, adds `--user-data-dir`, then starts the real app.
5. **An ad-hoc signature,** without the entitlements tied to the vendor's team.

## Why `--user-data-dir` isn't enough

| App | Still used outside it |
|---|---|
| Claude Desktop | `~/.claude.json` and `~/.claude` |
| Cursor | nearly everything in `~/.cursor`, plus `~/.claude` and `~/.codex/skills` |
| ChatGPT | finds the running original's session and quits |

Overriding the home folder fixes all three. The clone's home links to your real `~/.ssh`, `~/.gitconfig` and keychain folder, so those are shared on purpose.

## What was measured

Signed-out clones were traced for 20 to 40 seconds with a library that records file calls.

| App | Outside its own folders |
|---|---|
| Cursor 3.26.16, VS Code 1.149.1 | login keychain, system input folders |
| ChatGPT 26.1212.32238 | same, plus a read of the desktop picture, which it uses to tint its window |
| Obsidian 1.8.4, Notion 7.30.0 | same; Obsidian also looks for `package.json` in the folders above the app |

A Claude Desktop clone was clean in an earlier trace, and a second account signed in to one.

The tracer can't see Apple-signed child programs such as `zsh`, or work done by system services. **Not tested:** signing in to the other apps and anything that happens only after it, Claude's Cowork virtual machine, Intel Macs, and company-managed Macs.

## Things worth knowing

- **Sign-in links.** Claude and ChatGPT make themselves the default for `claude://` and `codex://` on every launch, even without declaring them. Each clone's launcher gives them back to the original. `appclone login` holds them for the clone while you sign in.
- **Keychain prompts.** macOS ties a keychain item to one exact build. When a refresh changes the app's main program, macOS asks once. A self-signed certificate doesn't avoid this.
- **ChatGPT** uses an item called `Codex Storage Key` whatever its product name is, so all its clones share it. The original didn't touch it in a short test.
- **Short paths.** Cursor and VS Code put a socket in their data folder and quit if its path is longer than 103 characters. Their clones reach it through a short link in `~/.appclone`.
- **Terminals inside a clone** use the clone's home folder. Anything not linked into it looks missing to them.
