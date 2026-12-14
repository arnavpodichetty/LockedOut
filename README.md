# LockedOut

A free, open-source app and website blocker for macOS. While a block is running, it closes distracting apps and blocks distracting websites.

![LockedOut’s Focus page](docs/screenshot.png)

## Features

- **Block apps** such as Messages, Discord and Slack. They close the moment they open.
- **Block websites** in every browser. In Safari and Chromium browsers (Chrome, Arc, Brave, Edge and others), you can also block specific pages (like YouTube Shorts) and keywords.
- **Hide notifications** and red badges from blocked apps until the block ends.
- **Exceptions** to keep the pages you need.
- **Blocks of up to two weeks**, started in one click.
- **Locked blocks** that can't be ended early, and an optional password for ending or restarting any other block. Blocklists can't be edited while a block that uses them is running.
- **Statistics** that stay on your Mac.
- **Automatic updates.** LockedOut checks for new versions once a day and asks before installing one. Updates wait until any locked block ends.

## Requirements

macOS 15 or later.

## Getting started

1. Open the DMG and drag LockedOut to Applications.
2. The first time, right-click LockedOut and choose **Open**. macOS asks because the app isn’t notarized.
3. When LockedOut asks, allow it in **System Settings › General › Login Items & Extensions**. Blocking doesn’t work until you do.
4. Click **Allow** when macOS asks whether LockedOut can control your browsers. This is how it blocks specific pages and keywords.
5. To hide notifications from blocked apps, turn on LockedOut in **System Settings › Privacy & Security › Full Disk Access**. macOS keeps notification settings in a protected place, so LockedOut needs this to change them.

## License

MIT. See [LICENSE](LICENSE).
