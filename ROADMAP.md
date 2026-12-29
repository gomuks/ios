# Roadmap
Features that are missing from the app, roughly in order of importance within each section.

## Missing compared to gomuks web

### Rooms and spaces
* [ ] Upgrading rooms (`/upgraderoom`).
* [ ] Browsing all rooms in a space, joining them, and adding or removing rooms.

### Composer
* [ ] Sending multiple files at once as a gallery.
* [ ] Reply options: starting a thread from a reply and replying within a thread.

### Messages and search
* [ ] Searching all rooms, limiting by date and including deleted messages. Only the current room can be searched.
* [ ] Choosing the link type when sharing: `matrix.to` or `matrix:`, and room ID or alias.

### Calls and widgets
* [ ] Widgets. Web embeds them as web pages, so this needs web views.
* [ ] Sharing screens other than the app itself before iOS 27, which needs a broadcast extension.
* [ ] More than one call at a time, and putting calls on hold.

### Account and settings
* [ ] First-time setup: logging into Matrix, verifying, and resetting encryption.
* [ ] Key export and import, and restoring key backups.
* [ ] Push rule editor.
* [ ] Creating, editing, reordering and subscribing to sticker and emoji packs.
* [ ] Editing in the room state explorer.
* [ ] Backends that are bundled in the app. Only remote ones can be added.
* [ ] Changing the address, username or password of a backend without logging out.

Browser-specific settings like custom CSS, favicons and window titles are left out intentionally.

## Missing compared to the Android wrapper
* [ ] Opening `matrix.to` links from other apps. Only the owner of the domain can enable that on iOS, but the share
  extension could recognize the links. `matrix:` links already work.

## Missing compared to other iOS messaging apps

### Messages
* [ ] Forwarding messages.
* [ ] An unread divider and jumping to the first unread message.
* [ ] Playback speed for voice messages, and using the earpiece when the phone is held to the ear.
* [ ] Swiping between images and a media gallery for each room.
* [ ] Creating polls with a form.
* [ ] Jumping to a date.
* [ ] Translating messages.
* [ ] Scheduled messages.

### System integration
* [ ] App lock with Face ID.
* [ ] Siri, Shortcuts and Spotlight.
* [ ] Home Screen widgets.
* [ ] Notification sounds for each room and Focus filters.
* [ ] Picture in picture for videos.
* [ ] Localization. The app is only in English.

### iPad
* [ ] Drag and drop.
* [ ] Keyboard shortcuts other than ⌘↩ for sending.
* [ ] Multiple windows.
