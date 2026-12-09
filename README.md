# DriveSync

A small macOS menu bar app that keeps Google Drive folders in sync with folders on your Mac –
in both directions. Google Docs, Sheets and Slides are stored on the Mac as real Word, Excel and
PowerPoint files, not as shortcuts.

Made for everyone for whom “Google Drive for desktop” isn’t enough because they need their
documents locally as real files – to search, archive, process further or to work on them in Word
and Excel.

## Contents

- [Features](#features)
- [Safety rules](#safety-rules)
- [Requirements](#requirements)
- [Installation](#installation)
  - [1. Install the developer tools](#1-install-the-developer-tools)
  - [2. Build and install DriveSync](#2-build-and-install-drivesync)
  - [3. Create Google credentials](#3-create-google-credentials)
  - [4. Set up DriveSync](#4-set-up-drivesync)
- [Usage](#usage)
- [How syncing works](#how-syncing-works)
- [Files and locations](#files-and-locations)
- [Updating and uninstalling](#updating-and-uninstalling)
- [Troubleshooting](#troubleshooting)
- [Known limitations](#known-limitations)
- [Privacy](#privacy)
- [Development](#development)

## Features

- **Multiple folder pairs** – each pairs one Drive folder (or all of “My Drive”) with a folder on
  your Mac. Every pair can be synced on its own, paused, and checked on its own schedule.
- **Real Office files** – Google Docs → `.docx`, Sheets → `.xlsx`, Slides → `.pptx`,
  Drawings → `.pdf`. Edit such a file on the Mac and the change is written back into the same
  Google document.
- **Two-way sync** – new, changed, renamed, moved and deleted files and folders.
- **Quick to react** – local changes are synced about 10 seconds after saving; Drive is checked
  on the schedule you choose.
- **Traceable** – one log per folder pair and automatic backups before every destructive change.

## Safety rules

DriveSync is deliberately cautious. These rules always apply:

1. **Nothing is deleted without asking.** When something was deleted on one side (file or
   folder), it shows up in the **“Please decide”** window:
   - *Confirm* deletes it on the other side too (Trash on the Mac or in Drive).
   - *Reject* restores it from the other side.
2. **Nothing new is uploaded without asking.** New files and folders on the Mac show up there as
   well:
   - *Confirm* uploads them to Drive.
   - *Reject* keeps them on the Mac only – DriveSync won’t ask again (for a folder this also
     covers everything that ends up in it later).
3. **Nothing is deleted or overwritten without a backup.** The old version is copied to
   `~/Library/Application Support/DriveSync/Backups/` first – including versions from Drive,
   which are downloaded for that purpose. If the backup fails, the change is not made. Backups
   are never deleted automatically.
4. **Conflicts never lose data.** If a file was changed on both sides, the Drive version wins;
   your local version is kept as `… (conflict <date>).ext` and offered for upload.
5. **If a local folder is missing** (e.g. an external disk isn’t connected), syncing that pair
   stops instead of treating it as “everything was deleted”.

Changed files are synced without asking – with a backup of the version being overwritten.

## Requirements

- macOS 14 (Sonoma) or later
- The Xcode Command Line Tools (free, about 1–2 GB). Xcode itself is **not** required.
- A Google account (personal or Google Workspace)
- About 15 minutes for the one-time setup

## Installation

DriveSync is built from source. That sounds harder than it is: it’s a few commands in the
Terminal. Open the **Terminal** app (Applications → Utilities → Terminal).

### 1. Install the developer tools

```bash
xcode-select --install
```

A dialog opens – click **Install** and wait. If you see “command line tools are already
installed”, you’re all set.

Check:

```bash
swift --version
```

It should print a Swift version of 5.10 or later.

### 2. Build and install DriveSync

```bash
git clone https://github.com/derpixler/DriveSync.git
cd DriveSync
./build.sh --install
```

The first build takes about a minute. Afterwards the app is at `~/Applications/DriveSync.app`.
Start it:

```bash
open ~/Applications/DriveSync.app
```

A cloud icon appears in the menu bar at the top right. DriveSync has no Dock icon – that’s
intended.

### 3. Create Google credentials

DriveSync talks directly to the Google Drive API. Every installation needs its own OAuth client
from the Google Cloud Console. It’s free and a one-time step.

1. **Create a project**
   Open [console.cloud.google.com](https://console.cloud.google.com) and sign in with the Google
   account whose Drive you want to sync. Click the project picker at the top left →
   **New project** → name it e.g. `DriveSync` → **Create**. Then select the project at the top.

2. **Enable the Drive API**
   Menu → **APIs & Services → Library** → search for “Google Drive API” → **Enable**.

3. **Configure the consent screen**
   Menu → **APIs & Services → OAuth consent screen** (sometimes called “Google Auth Platform”)
   → **Get started**:
   - **App name:** `DriveSync`
   - **User support email:** your own address
   - **Audience:** **Internal** if offered (Google Workspace accounts only), otherwise **External**
   - **Contact email:** your own address
   - Accept the policy → **Create**

   > **Important:** don’t upload a **logo** and don’t enter an **app domain**. Both are optional
   > but would force a verification by Google.

4. **Only for audience “External”: publish the app**
   Under **Audience**, click **Publish app** and confirm.

   Why? While in “Testing”, Google sign-ins expire after 7 days and syncing would break every
   week. A verification by Google is not needed for your own use.

5. **Create the credentials**
   **Clients** (or **Credentials → Create credentials → OAuth client ID**):
   - **Application type:** **Desktop app**
   - **Name:** `DriveSync`
   - **Create**

   You get a **Client ID** and a **Client secret** – you’ll need both in a moment. They are also
   in the JSON file you can download there (`client_id`, `client_secret`).

> These credentials are yours alone. Don’t share them and don’t commit them to a Git repository
> (`client_secret_*.json` is already excluded in this repository’s `.gitignore`).

### 4. Set up DriveSync

1. Click the cloud in the menu bar → **Settings …**
2. Under **Google access**, enter the client ID and client secret → **Sign in with Google**.
3. In the browser, pick your Google account. When you see **“Google hasn’t verified this app”**,
   click **Advanced → Go to DriveSync** (it’s your own app) and **allow** access to Google
   Drive.
4. Under **Folder pairs**, click **Add folder pair …**:
   - **Drive folder:** **Choose …** → browse your Drive → **Sync “…”**.
     Choosing “My Drive” at the very top syncs your entire Drive.
   - **Local folder:** **Choose …** → ideally create a **new, empty folder**.
   - **Check Drive:** how often Drive is checked for changes.
   - **Apply**, then **Save**.
5. Optional: turn on **Launch at login**.

The first sync downloads the whole Drive folder. For large folders this takes a while – progress
is shown at the bottom of the settings window.

## Usage

### Menu bar

The icon shows the overall state:

| Icon | Meaning |
|---|---|
| Cloud | everything is fine |
| Circular arrows | a sync is running |
| Question mark | decisions pending (see “Please decide”) |
| Cloud with exclamation mark | an error occurred |

The menu lists every folder pair with its state (✓ up to date, ⟳ syncing, … queued,
? decision pending, ⚠︎ error, ⏸ paused). A pair’s submenu shows:

- status, last sync, error, check interval
- **Sync now** – this pair only
- **Open folder** / **Open log**

Also in the menu: **Sync all**, **Cancel sync** (work already done is kept), **Open backups**,
**Open app log**, **Settings …**.

### The “Please decide” window

Opens by itself as soon as there is something new to decide, and is otherwise reachable from the
menu. Select items (or **Select all**) and click **Confirm** or **Reject**. Anything you leave
undecided is shown again next time. What “Confirm” and “Reject” mean is shown above each group.

### Managing folder pairs

In the settings under **Folder pairs**:

- **Switch** on the left: pause / resume a pair
- **Edit …**: change the Drive folder, the local folder or the check interval
- **⊖**: remove a pair – this only stops syncing it, **nothing is deleted**

Pairs must not overlap: neither the same or a nested Drive folder nor nested local folders. While
all of “My Drive” is synced, no further pairs are possible.

## How syncing works

For each pair, DriveSync remembers what both sides looked like after the last sync. On every run
it compares both sides with that snapshot:

| Situation | What happens |
|---|---|
| file changed on the Mac | upload (backup of the Drive version first) |
| file changed in Drive | download (backup of the Mac version first) |
| changed on both sides | Drive wins, Mac version kept as a conflict copy |
| new on the Mac | asks: upload? |
| new in Drive | download |
| deleted on one side | asks: delete on the other side too? |
| renamed/moved | mirrored on the other side without transferring again |

**Triggers:**

- **Changes on the Mac** – DriveSync watches the local folders and syncs about 10 seconds after
  the last change. Anything saved while a sync is running is picked up right after it.
- **Changes in Drive** – on the pair’s check interval (default: 15 minutes), when the app starts,
  and on every sync triggered by a local change.
- **Manually** – “Sync now” or “Sync all”.

Pairs always run one after another, never at the same time. Downloads run up to 6 files in
parallel.

## Files and locations

| What | Where |
|---|---|
| App | `~/Applications/DriveSync.app` |
| Settings | `~/Library/Application Support/DriveSync/config.json` |
| Google sign-in (readable by your user only) | `~/Library/Application Support/DriveSync/tokens.json` |
| Sync snapshot per pair | `~/Library/Application Support/DriveSync/state*.json` |
| Backups | `~/Library/Application Support/DriveSync/Backups/<time>/<pair>/Mac|Drive/…` |
| Log per pair | `~/Library/Logs/DriveSync/<pair> [<id>].log` |
| App log | `~/Library/Logs/DriveSync.log` |

Logs are rotated at 5 MB (at most two files per log). Backups grow with every change and are
never cleaned up automatically – have a look now and then.

### Command line

For testing and scripts (use while the app is not running):

```bash
~/Applications/DriveSync.app/Contents/MacOS/DriveSync --sign-in    # Google sign-in
~/Applications/DriveSync.app/Contents/MacOS/DriveSync --sync-once  # sync all active pairs once
```

`--sync-once` makes no decisions: deletions and new local files are only listed as pending.

## Updating and uninstalling

**Update:**

```bash
cd DriveSync
git pull
./build.sh --install
open ~/Applications/DriveSync.app
```

Settings, sign-in and sync state are kept.

**Uninstall:**

1. If enabled, turn off **Launch at login** in the settings
2. Menu → **Quit DriveSync**
3. Delete:
   ```bash
   rm -rf ~/Applications/DriveSync.app
   rm -rf ~/Library/Application\ Support/DriveSync   # careful: also contains the backups
   rm -rf ~/Library/Logs/DriveSync ~/Library/Logs/DriveSync.log*
   ```
4. Revoke Google access: [myaccount.google.com/permissions](https://myaccount.google.com/permissions)

Your synced files on the Mac and in Drive are not touched.

## Troubleshooting

| Problem | Solution |
|---|---|
| “Access blocked … app is being tested” | Consent screen → Audience → **Publish app** (or add yourself as a test user) |
| “Sign-in expired or revoked” | App is still in “Testing” (7-day limit) → publish it, then sign in again |
| “Please sign in again to enable uploads” | Menu → **Sign in to Google again** (the current sign-in is read-only) |
| Nothing happens | Is the pair paused (⏸)? Check the pair’s log |
| A new file is not uploaded | It’s waiting for approval → menu → **decision(s) pending …** |
| “Local folder … is missing” | Local folder deleted/renamed or disk not connected |
| `swift: command not found` | Repeat step 1: `xcode-select --install` |

## Known limitations

- **Writing back Google documents is lossy.** Comments, suggestions and some formatting of a
  Google Doc can get lost when the `.docx` version from the Mac is written back. The previous
  version is in the backup and in Google’s version history.
- Not supported: **“Shared with me”** and **shared drives**, Google Forms, Sites and shortcuts
  (they are skipped).
- Every run reads the pair’s complete folder structure in Drive. For very large folders (e.g. all
  of “My Drive”) each run takes correspondingly long.
- Files that are still being written (changed within the last 5 seconds) are picked up on the
  next run.
- The app is only signed locally. Copied to another Mac, macOS blocks it – build it from source
  there as well.

## Privacy

DriveSync only talks to Google (sign-in and Drive API). There is no server of its own, no
telemetry and no sharing of data. Credentials and sign-in stay on your Mac.

The permission “See, edit, create and delete all of your Google Drive files” technically covers
your whole Drive; DriveSync only works in the folders you set up as pairs.

## Development

```bash
swift build             # debug build
./build.sh              # app bundle in build/DriveSync.app
./build.sh --install    # also copy to ~/Applications
```

| File | Contents |
|---|---|
| `SyncEngine.swift` | sync logic, decisions, backups |
| `DriveAPI.swift` | Google Drive API (read, export, upload) |
| `OAuth.swift` | Google sign-in (loopback + PKCE) |
| `SyncController.swift` | queue, schedules, folder watching |
| `App.swift` | menu, settings, command line |
| `DecisionWindow.swift` | “Please decide” window |
| `DriveFolderPicker.swift` | Drive folder picker |
| `FolderWatcher.swift` | watching local folders (FSEvents) |
| `Config.swift` | settings, paths, logs |
