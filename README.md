# Perch

iMessage in your menu bar. The people you talked to last sit in the menu bar as avatars. Click one and a glass panel grows out of the menu bar with that thread: read it, type a note, drop files in, drag photos out. The expand button opens the thread in Messages.

Requires macOS 26 or later.

## Install

Download [Perch.dmg](https://github.com/justinbaduaa/perch/releases/latest/download/Perch.dmg), the newest release, and drag Perch to Applications. It isn't notarized, so macOS blocks the first open: click Open Anyway in System Settings > Privacy & Security. `./build.sh` builds the same `build/Perch.app` and `build/Perch.dmg` locally.

Perch updates itself. Every 6 hours it checks GitHub for a newer release, and when there is one it installs it while the panel is closed and relaunches. It only installs a copy signed with Perch's certificate, so permissions carry over. Builds from a checkout (version 0.1) never update.

The first launch walks you through setup. Perch needs two permissions to read and send messages.

1. Click **Allow** next to Full Disk Access. System Settings opens with a small guide beside it. On macOS 27.2 or earlier, drag Perch from the guide into the list, or turn it on if it's already there. On macOS 27.3 or later, turn on Perch, choose **Bypass System Protections** and confirm. Perch picks up where you left off if macOS restarts it.
2. Click **Allow** next to Messages and approve the macOS prompt. If you denied it earlier, the button opens System Settings, where you turn on Messages under Perch.

Next come two optional ones, Contacts for names and photos, and Accessibility for reactions and replies. Newer versions of macOS call that second one Device Control and Data Access (27.0 to 27.2) or System & App Protection Override (27.3 and later). Then you try clicking a face, dragging a photo onto one and pressing the shortcut. Nothing is sent unless you send it, and Perch takes the practice photo back out when you move on. Perch asks for the microphone, notifications and screen recording the first time you use them. If you use CleanShot X, it handles screen capture.

Right-click Perch and choose **Settings…** for everything below. Perch shows in the Dock only while Settings or the welcome is open. Under **Permissions** you can see every permission or replay the welcome. Click **Allowed** to manage a permission in System Settings.

Perch reloads names and photos when you grant Contacts access or edit a contact. If a phone number still appears, click the refresh arrow next to Contacts to try again.

Under **Appearance**, follow the system theme or pick Light or Dark. Adjust glass opacity up to 100% for a solid background. Pick a preset or custom color for unread rings. Perch saves changes as you make them.

Under **Menu Bar**, decide who shows there. The preview at the top changes as you go.

- **Up to** sets the most faces, from 1 to 9. The default is five.
- Click the pin next to a chat to keep it there. Pinned chats come first, in the order you pinned them, and raise the limit if they need the room. Recent chats fill the spots left.
- Click the eye to hide a chat. It stays out even when they write, but you can still find it in Perch search, and nothing changes in Messages.
- Choose **Only Pinned** to leave recent chats out. If nothing is pinned, click the Perch icon to search.
- **Restore Defaults** goes back to five recent chats. **Undo** brings your choices back until you change something or quit Perch.

Right-click an avatar or a search result to pin it, hide it or show only that person. **Show Everyone Again** in the same menu undoes that.

Press **⌃⌥P** (Control–Option–P) from any app to open chat search. Press it again to close the list.

While the Perch panel has keyboard focus, **⌥↑** and **⌥↓** switch to the previous and next conversations in chat list order. In Search they move the highlight. **⌘1** through **⌘9** open the corresponding menu bar avatars from left to right. **⌘K** opens Search or selects the current query. Perch keeps each draft in memory while you switch chats.

Under **Shortcuts**, change any shortcut. Click its field and press the new keys, or click × to turn it off.

To move Perch, hold **⌘** and drag the compact stack of avatars left or right along the menu bar. Release the mouse, then release **⌘**.

These grants survive updates because every build is signed with Perch's own certificate, `~/.config/perch/perch.p12`. Without that file `build.sh` signs ad-hoc, and each build asks again.

## Release

```sh
git tag v0.3 && git push origin v0.3
```

GitHub then builds Perch, runs the tests and publishes Perch.dmg and Perch.zip as that version. The download link above moves to it, and installed copies update from the zip. The certificate is the repo secret `PERCH_P12`, the base64 of `perch.p12`. Keep a copy of that file somewhere safe: a release signed with any other certificate makes everyone grant Full Disk Access and the rest again.

## Interactions

- Right-click an avatar or a chat in the list behind "•••" to change its menu bar visibility, mark it as read or unread, hide alerts or open it in Messages.
- Avatars overlap in the menu bar, and the item is only as wide as that stack (86 pt with six slots). When the pointer is over them or the panel is open, they spread out side by side in a glass capsule floating over the menu bar, so nothing else in the menu bar moves. The hovered avatar's name and last activity show in a pill under it.
- A ring marks an unread chat in the menu bar and chat list. The default color is blue.
- Click "•••" to see all chats. Type to filter, use ↑ and ↓ to move through the results, and press Return to open the highlighted chat. Return opens the first match if you haven't moved the selection.
- Clicking an avatar shows its name in a pill, which grows into the panel. Clicking another one slides the panel over; clicking the same one, or anywhere else, closes it.
- With the panel open, hovering another avatar changes the composer to "Switch to …".
- A message you send shows at once with Sending… under it, and goes out after the ones before it, so they arrive in order. Your last message then says Sent, Delivered, Read or Not Delivered, as in Messages. A failed send puts your text back.
- Drag a file toward the faces in the menu bar and a pill drops under the nearest one, "Drop to Ashley", following you from face to face. Let go and that chat opens with the file in its message box.
- Dropped files, pasted files and pictures (⌘V), files attached with + and screen captures wait in the message box with an × each; the arrow or Return sends them, then your text.
- The microphone records a voice note, with a live waveform: the arrow stops and sends it, × throws it away.
- Screenshot or Record, under +, opens CleanShot X's All-In-One if it's installed: pick an area, window or display, then take a screenshot, a recording or a GIF, and Perch picks up the file from CleanShot's media folder. Without CleanShot it opens macOS's capture toolbar, for a screenshot or a recording; stop a recording with ⌃⌘⎋, since the menu bar's Stop Sharing cancels without a file. The capture then waits in the composer for Send. QuickTime-format recordings are re-encoded as HEVC to fit iMessage's size limit.
- Scrolled up in a thread, a round arrow sits above the message box; click it to scroll back down to the newest message.
- Click anywhere on a voice note to play or pause it. One plays at a time, and closing the panel stops it.
- Links show as cards with the page's picture, title and site, read from the preview Messages saved, so Perch fetches nothing itself. Click one to open it.
- Your reaction appears in blue on the bubble. Perch shows "Sending reaction…" until Messages records the change. If Perch can't confirm it, click Retry under that message. Perch checks first so a late confirmation won't make a retry undo your reaction.
- If you hid Messages, click Show & Retry to let Perch show it and finish the reaction. If Perch can't identify a reply, use Open in Messages to react there.
- Four or more photos in one message sit in a stack under their count, as in Messages; click the count to open them out into a grid. Clicking a photo zooms it into Quick Look; the arrow keys step through the chat's media. Drag a photo out to copy the file.
- Double-click a message to react: ❤️ 👍 👎 😂 ‼️ ❓, then your five most recent emoji (the same row as Messages) and a smiley for any other. Your current one takes it off. Custom emoji go out in the default skin tone. Right-click for the same reactions, Reply, Copy, Share, Show in Finder, Forward to and Remind me. A reminder shows under its message until it fires.
- Click the pencil in the search field to start a chat. Type a name, number or email, and add more people for a group. If you already have a chat with exactly those people, the message goes there. Otherwise Messages starts it, and Perch opens it once it's in chat.db.
- Right-click your own iMessage and choose **Undo Send** within two minutes. It goes once Messages confirms it.
- In a one-to-one chat, Perch shows when they're typing and when their notifications are silenced, with **Notify Anyway** when Messages offers it. They see you typing too. Messages only shows typing in its window, so that needs the window open, behind other windows or on another Space is fine, and opening a chat in Perch selects it there. Perch never opens the window for this, and leaves a draft in Messages alone. **Delivered Quietly** and Notify Anyway don't need the window.
- Right-click your own message and choose **Edit** to change it, within Messages' limits: 15 minutes after sending, five times, iMessage only. Return saves and Esc cancels. Perch shows "Saving edit…" until Messages records it, and says so if Messages didn't.
- Swipe their message right or yours left with two fingers, past the arrow, to reply in its thread. That opens its thread, as the menu's Reply does. A reply has a small, faint copy of the message it answers above it, with a line between them. Click that, or the count under the message, to see the whole thread over the blurred chat and reply in it; Esc or a click beside it closes it.
- Reactions, replies, edits, read state and Hide Alerts go through [Beeper's platform-imessage](https://github.com/beeper/platform-imessage), which controls Messages through Accessibility.
- Right-click the menu bar item to quit.
- The expand button, and Open in Messages, open the thread in Messages, group chats included. Reduce Motion skips the grow and spread animations.

## Not supported

- Native voice-message bubbles. Voice notes arrive as audio files, which play inline in Messages.
- Deleting or unsending.

## Develop

```sh
./scripts/perch-swift test                              # reads a fixture chat.db
open build/Perch.app --env PERCH_DB=/path/to/chat.db   # another database; sends only pretend
```

Use `./scripts/perch-swift` for builds and tests. It temporarily patches Beeper's SwiftPM checkout to require a unique match for inline replies and press each tapback at most once. Messages needs time to save a reaction before Escape closes its picker. Perch waits for the picker to close on its own and uses Escape only if it stays open. It checks the saved reaction before offering a retry. The script reverses the patch on exit.
