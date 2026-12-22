# Perch

iMessage in your menu bar. The people you text most recently sit up there as little faces, and you can read and reply without opening Messages.

## Why I built it

When I'm working, I want to know who texted me without getting a notification for it. With Perch I can glance up, and if there's a blue ring around someone's face, they texted me.

Replying was the other problem. To send one quick text I had to stop what I was doing, switch to Messages, find the chat and reply from there. Now I click a face, type, hit Return and get back to work.

I started building it for myself, then shared it with friends. I've been using it for about two months now, and I think it's ready for other people.

## Installation

**[⬇ Download Perch.dmg (latest version)](https://github.com/justinbaduaa/perch/releases/latest/download/Perch.dmg)**

You need macOS 26 or later.

1. Download the DMG above (or pick any version from the [Releases](../../releases) page).
2. Open the DMG and drag **Perch** into your **Applications** folder.

### "Perch can't be opened" warning

Perch isn't signed with an Apple Developer ID or notarized (that requires a paid Apple Developer account), so macOS will block it the first time you open it.

To fix it, run this in Terminal after copying Perch to Applications:

```sh
xattr -d com.apple.quarantine /Applications/Perch.app
```

Or try to open Perch once, then go to **System Settings → Privacy & Security**, scroll down and click **Open Anyway**.

You only need to do this once. After that Perch updates itself (it checks every 6 hours), and those updates don't trigger the warning.

### Permissions

The first time you open Perch, it walks you through setup. It needs two permissions:

1. **Full Disk Access**, to read your messages. Click **Allow** and System Settings opens with a small guide beside it. On macOS 27.2 or earlier, drag Perch from the guide into the list, or turn it on if it's already there. On macOS 27.3 or later, turn on Perch, choose **Bypass System Protections** and confirm.
2. **Messages**, to send them. Click **Allow** and approve the prompt.

Contacts and Accessibility are optional. Contacts gives you names and photos. Accessibility gives you reactions and replies to a specific message. Newer versions of macOS call Accessibility **Device Control and Data Access** (27.0 to 27.2) or **System & App Protection Override** (27.3 and later).

Your messages stay on your Mac. Perch reads them from the Messages app's own database and sends through Messages. The only thing it goes online for is checking GitHub for updates.

## Things to try

- Drag a file or photo up to someone's face and drop it in the box that says "Drop to" and their name.
- Swipe a message sideways with two fingers to reply to it.
- Double-click a message to react.
- Press **⌃⌥P** in any app to search your chats.
- Right-click Perch and choose **Settings…** to pin people, hide people or change the ring color.

The [guide](docs/guide.md) covers everything else.

## Credits

Reactions, replies and edits go through [Beeper's platform-imessage](https://github.com/beeper/platform-imessage).

To build Perch yourself, see [docs/develop.md](docs/develop.md).
