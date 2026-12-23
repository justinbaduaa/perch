# Perch

iMessage in your Mac's menu bar.

<img src="docs/chat.png" width="420" alt="Perch open under the menu bar, with a chat">

## Why I built it

When I'm working I want to see who texted me without getting notifications. With Perch I just glance up. A blue ring means they texted.

![Faces in the menu bar, with blue rings around the unread ones](docs/glance.png)

I can text back right there too, without stopping my work to open Messages.

I built it for myself, then shared it with friends. After about two months of using it, I think it's ready for everyone else.

## Install

**[⬇ Download Perch.dmg](https://github.com/justinbaduaa/perch/releases/latest/download/Perch.dmg)** (macOS 26 or later)

1. Open the DMG and drag **Perch** into **Applications**.
2. Paste this into Terminal. macOS blocks Perch without it, because I don't pay for an Apple Developer account.

   ```sh
   xattr -d com.apple.quarantine /Applications/Perch.app
   ```

3. Open Perch and it walks you through the rest.

Perch updates itself after that. Your messages stay on your Mac.

## Try this

Drag a photo onto someone to send it. Double-click a message to react. Swipe one with two fingers to reply.

<img src="docs/drop.png" width="420" alt="Dropping a photo on a face in the menu bar">

[Everything else it does](docs/guide.md) · [Build it yourself](docs/develop.md)

Reactions and replies use [Beeper's platform-imessage](https://github.com/beeper/platform-imessage).
