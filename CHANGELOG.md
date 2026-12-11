---
changelog: "0.1"
product:
  name: Knit for iOS
  vendor: Knit
  homepage: https://getknit.app
  id: knit-ios
  description: Offline, serverless, end-to-end encrypted mesh messenger for iPhone.
  platforms: [ios]
  category: Communication
document:
  updated: 2026-12-02T00:00:00Z
  coverage: complete
  canonical: https://github.com/getknit/knit-ios/blob/main/CHANGELOG.md
  locale: en
---

# Knit for iOS changelog

## Unreleased

### Added

- Internet relays carry direct messages with people you've messaged before when you're out of Bluetooth
  range. They stay off until you turn them on in Settings, and the relay can't read your messages, though it
  sees your IP address and which phones talk to each other.
- Post-quantum encryption for direct messages is built in and turns on in a future release. Once it's on,
  chats between up-to-date phones switch over on their own when every iPhone involved runs iOS 26 or later,
  and messages sent that way stay unreadable to anyone who records them now and gets a quantum computer later.

### Changed

- Bluetooth scanners now see a tag in place of your iPhone's Knit ID, changing every 15 minutes while Knit is
  open and at Knit's next wake in the background. A phone that links with yours still learns who you are, as
  does anyone listening to a link with Knit for Android 2.11 or older.

### Fixed

- Your phone no longer tells someone who added you by your link or code that you're connected, or sends them
  your profile, just because it delivered their Nearby posts or group messages. Their request still waits in
  Message requests for you.
- During setup, the note under the name field now shows in full above the keyboard at larger text sizes. Its
  last lines used to hide behind the Skip for now button.

## 1.2.0 — 2026-12-02

> Send your location from any chat, and turn on Link previews to show where a link goes before anyone opens
> it. Adding someone by their link or code now asks them to add you back.

### Added

- Adding someone from their link or code now sends them a request to add you back, once your phones can reach
  each other over Bluetooth, directly or through other phones. It waits in their Message requests, where they
  can add you, block you or dismiss it.
- A location someone shares from Knit for Android now shows as a card with its coordinates and how accurate
  they are, and a tap opens it in Maps. Chat lists, notifications and replies name it as a location instead of
  printing the coordinates.
- Send your location from the ⋯ menu in any chat. Knit reads where you are only when you tap Send Your
  Location, and a location posted in Nearby is visible to everyone in range.
- Turn on Link previews in Settings and links you send carry the page's title and picture, so people see
  where a link goes before they open it. Knit fetches the page as you type or paste the link, and the site
  sees your IP address.

## 1.1.0 — 2026-11-26

> Voice messages now work in direct messages and groups, and a group can have a photo. Your iPhone sends far
> less repeat traffic, and a phone you pass for only a few seconds still gets its messages.

### Added

- Send voice messages in direct messages and groups: hold the mic beside the message field to record, or slide
  up to record without holding. Android phones running Knit play them too, and the sample chats have two to
  try.
- Groups can now have a photo. Anyone in a group can set one from Group info, and everyone in it sees it, on
  iPhone and Android alike. Like the group's name, the photo travels unencrypted, so phones that carry the
  group's messages can see it.

### Changed

- Your iPhone now sends far less repeat traffic, which saves airtime and battery on every phone nearby.
  Outside a busy group, it stops resending the members old messages their phones had dropped, and it no longer
  answers a message you already have with a fresh delivery tick every ten minutes.
- When your iPhone passes another phone for a few seconds, it now sends that phone's own messages first, a
  little at a time, so a short meeting still delivers them. An iPhone carrying all it can for others also
  stops resending messages the other phone turned down.
- A contact who shares a name with a stranger now goes back to just their name once your iPhone hasn't heard
  from the stranger for a week. The stranger keeps the alias, and both show it again if your iPhone hears from
  the stranger later.

### Fixed

- Direct messages could stop opening for hours when two people started a chat at the same moment, or when one
  phone was restored or reset its encryption twice in a row. Your iPhone now brings both sides back in step on
  its own, and messages sent in the meantime still arrive.
- Editing your name or photo while your iPhone briefly couldn't read your saved profile could send everyone a
  profile with no name. Knit now skips that edit instead, so people keep seeing your name, and you can make
  the change again.

## 1.0.1 — 2026-11-22

> Bluetooth links between phones on current versions of Knit are now encrypted. Web addresses in messages open
> with a tap, and Content filtering screens names and statuses too.

### Added

- Tap a web address in a message to open it, even one the sender started with www rather than https://. A Knit
  contact link goes straight to Add contact instead of Safari.
- Your iPhone keeps linking with Android phones once they stop broadcasting who they are over Bluetooth,
  just as it does with any other phone, and still recognizes your contacts among them before they connect.
  Your iPhone's own Bluetooth signal names it, as before.
- Your iPhone now gives each contact a private key that will let their phone recognize yours once Knit stops
  showing your ID to Bluetooth scanners. Only people you've accepted, verified or written to get one, and
  blocking someone gives everyone else a new key.
- Bluetooth connections between phones on this version, or on the matching Knit for Android update, are
  encrypted, so a radio listening nearby can't read what crosses them, such as who messages whom (knit-next
  #286). Connections with older Android versions stay unencrypted, as before.
- With Content filtering on, someone whose name or status uses slurs or profanity now shows under their
  alias, and a group whose name has a slur shows its members' names instead. Knit won't let you set such a
  name or status for yourself either.

### Fixed

- Knit refused to send a Nearby post with a lone "x" in it, like "2 x 3" or a kiss at the end, and hid one
  that someone else sent. Those posts now go through.

## 1.0.0 — 2026-11-21

> The first release of Knit for iPhone: message the people around you over Bluetooth, with no cell service,
> account or server.

### Added

- Knit for iPhone has its first screens: onboarding, the Nearby room, direct messages and message requests,
  profiles with safety numbers, Settings and Diagnostics. It finds people over Bluetooth while it's open and
  stays linked to them in the background, where phones that can wake it deliver messages at once.
- Knit stays readable at the largest text sizes, and its text and buttons meet the contrast WCAG AA sets for
  normal text. Chats, message requests and onboarding rearrange as the text grows, so names and buttons keep
  their room.
- Tap New message to write to someone you've chatted with or verified, or pick up to seven of them to start a
  group you can rename or leave. Groups started on Android phones work too, and group messages that reached
  your iPhone in the day before you update show up in their chats.
- A person's profile now shows your code, and Scan their code reads theirs with the camera, so you can verify
  someone without reading forty digits aloud. It works with Android phones too, and Knit asks for the camera
  the first time you scan.
- Add contact, under New message, adds someone you've never chatted with: scan their code to add them
  verified, or swap contact links when you're apart. Both work with Android phones, and tapping a contact
  link someone sends you opens Add contact.
- When your iPhone loses its last connection with Knit in the background, it now finds nearby phones and
  reconnects on its own instead of waiting for you to open the app. If the phones it finds won't connect, it
  stops after a few tries until Knit is next open.
- Photos and profile pictures now pass through an iPhone on their way across the mesh. A phone that asks for
  one gets the iPhone's copy, or the iPhone fetches it first, so the picture reaches people its sender never
  meets.
- Chats, profiles and groups now show each person's photo, or their initial on a color that's the same on
  every phone, Android included. Set your own photo in your profile, and tap anyone's photo to see it full
  size. People nearby see your photo, just like your name.
- Send photos in Nearby, direct messages and groups, see the ones Android phones send, and tap any photo to
  view it full size or save it to Photos. Those sent in direct messages and groups are end-to-end encrypted,
  while photos in Nearby are public, like everything posted there.
- Android phones can now show how much of a photo from your iPhone has arrived, with a ring that fills and a
  count such as 84 kB of 204 kB. Photos your iPhone passes on for other people get the ring too, on Android
  versions that have it.
- A photo coming to your iPhone now fills a ring as it arrives, with a count such as 84 kB of 205 kB. On a
  slow Bluetooth link you can tell a photo that's on its way from one still waiting for a phone that has it.
- A photo in a chat that's cut off partway, when someone walks out of range or turns Bluetooth off, now
  picks up where it stopped once the phones reconnect. That works both ways with Android versions that have
  it, while Knit stays running.
- Block someone from their profile or a message request, and what they send stops showing on your iPhone,
  without them being told. Your iPhone still passes their messages on to others, and Settings lists everyone
  you've blocked so you can unblock them.
- Report someone from a message's menu, their profile or their request, and your iPhone deletes the message
  and blocks them without telling them. Choose Report and Email Knit to send the Knit team what you reported,
  minus any photo, and the team reads it within 24 hours.
- Onboarding now asks you to agree to Knit's terms of use, which are for people 18 and older and rule out
  harassment, sexual content involving minors, illegal content and spam. If you set Knit up before the terms
  changed, you'll see them once at your next launch, and Settings keeps them beside Report a problem.
- Content filtering hides explicit photos from other people until you tap them, and shows an initial in place
  of an explicit profile picture. Your iPhone checks each photo itself, and Knit won't post an explicit photo
  in Nearby or use one as your profile picture.
- Content filtering also hides abusive messages from other people until you tap them, in chats, the chat list
  and notifications. Your iPhone checks each message as it arrives, and Knit won't post abuse or profanity in
  Nearby, where everyone in range reads it.
- Content filtering now catches slurs aimed at a person in direct messages and groups, not only in Nearby. It
  uses the same word list as Knit for Android, so both phones hide the same words.
- Long-press a message to copy or delete it, or swipe a chat or request to delete it and Nearby to clear it.
  Only your iPhone forgets them: other phones keep their copies, and you stay in any group whose chat you
  delete.
- Long-press a message to react with one of six emoji, and see the reactions Android phones send, whichever
  emoji they pick. Reactions to and from older phones travel unencrypted, so phones that pass them on can see
  who reacted, though never what the message says.
- Scroll up into a chat's older messages and Knit keeps your place as new ones arrive, with a button in the
  corner that jumps back to the newest. Sending a message still takes you straight down to it.
- GIFs and animated stickers now play in chats and full screen, including ones sent from Android phones, and
  the chat list calls them GIFs. They stay still if you turn off Auto-Play Animated Images in Settings.
- Settings has a Support Knit page that rates Knit on the App Store or shares it with a friend. On the US App
  Store it also links to Ko-fi, Liberapay and GitHub Sponsors, for anyone who wants to leave a tip.
- Swipe a message or choose Reply from its menu to answer it with a quote, and tap the quote to jump back to
  the original. Replies work in Nearby, direct messages and groups, including with Android phones.
- See when someone is typing, at the bottom of a chat in Nearby, direct messages and groups, and let them see
  when you are, on Android phones too. Typing indicators travel unencrypted, and only to the phones linked
  directly to yours.
- Type @ in Nearby, a direct message or a group to mention someone, including people on Android phones. Names
  you mention stand out in the message, and a message that mentions you gets a notification of its own.
- Pick @everyone when you type @ in a group to mention every other member at once. Each of them sees the name
  stand out and gets a mention notification, on Android phones too.
- Each chat in your list now shows how many messages you haven't read, and opening the chat clears the count.
  Knit's icon adds up your direct messages and groups, while Nearby keeps its count on its own row.
- Direct and group messages now have forward secrecy between phones running Knit for iPhone or Knit for
  Android 2.3 and later, so keys stolen later can't open messages sealed under keys Knit already replaced.
  Reactions and delivery ticks are sealed too, while older phones keep the earlier encryption.
- When Knit crashes or stops responding, Settings › Diagnostics saves a report on your iPhone. Copy it, share
  it or open a GitHub bug form filled in from it, and nothing leaves the phone unless you send it.
- Try sample chats, on the chat list's first-run card and in Settings, shows Knit with made-up people when
  nobody's nearby. A banner stays above them, and nothing you send there reaches anyone.

### Changed

- When you block someone, you keep seeing the name and status they had at the time, their photo turns into
  their initial, and Knit stops downloading it. Unblock them and their latest name and photo come back.
- A reply's quote now shows the answered message's words as your iPhone has them, under the name you know
  its author by. When your iPhone lacks that message, the quote says so, and one that doesn't match shows as
  unavailable.
- Your iPhone now links with any nearby Android phone within about 30 seconds of both opening Knit. Some
  Android phones used to take several minutes to find it, and longer when their screen was off.
- Knit now wears Knit for Android's coral, groups each person's messages with a date over every day, and puts
  your picture at the top of Chats as the way into Settings. On iOS 26 and later its buttons and composer use
  Liquid Glass, and Increase Contrast deepens its text colors.
- Your iPhone now asks nearby phones which of them has a photo and fetches it from just one, straight from
  the phone that posted it whenever that phone still has it. Messages now rarely wait behind several copies
  of the same photo.
- An Android phone sending your iPhone a photo now sees how fast it arrives, so if the copy stalls, others
  waiting for that photo start getting theirs about 15 seconds later. Your iPhone also waits on a photo a
  phone says is coming instead of fetching another copy.
- Fewer spare copies of a photo now hold up your messages. Once your iPhone has a photo, or turns to another
  phone for it, it tells the Android phones it asked to drop any copy they haven't started sending.
- Chats now draws no lines between rows, shows shorter times such as "7m" and "Tue", and drops the second
  ring around your picture. Longer explanations in Settings now sit behind info buttons, and the encryption
  sheet fits its text.
- Photos and GIFs you send now leave at the size Android's do, about half for a photo and usually far less
  for a GIF, so they cross the mesh faster. A photo you send again keeps its quality.
- A photo you save from Knit and send again now goes as the same copy, so phones that already have it don't
  fetch it, and a GIF keeps moving. When someone in a chat shares a photo your iPhone has, it shows its own
  copy.
- A message you send while a photo is going out now arrives in about two seconds instead of minutes, because
  your iPhone paces the photo by what the other phone reports taking in. Until Android phones update to report
  it, photos you send them go more slowly than before.
- A photo that none of the phones nearby has no longer keeps your iPhone and the Android phones around it
  asking each other for it every few minutes. After a day, your iPhone looks for a missing photo only a few
  times a day.
- Android phones set to ask before large Bluetooth downloads now ask before fetching a photo from your iPhone
  that's over their limit, as they already do for photos from Android. A big photo in Nearby also spreads more
  slowly between those phones.

## About this file

This heading does not match the release-heading grammar, so a consumer skips it, the same way it skips
`## Unreleased` above.

New entries are held to `.agents/rules/changelog.md`: two sentences, about forty words, run through the
`humanizer` skill. Released sections are a published record and are never restyled.

This changelog follows the provisional changelog standard drafted at [whatsnew.fyi](https://whatsnew.fyi):
YAML frontmatter, one `##` heading per release, newest first, and
[Keep a Changelog](https://keepachangelog.com)'s categories.
