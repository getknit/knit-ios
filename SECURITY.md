# Security policy

Knit for iOS is an end-to-end encrypted mesh messenger, and security reports are taken seriously. It ships
as-is, with no warranty and no guaranteed response time ([`CONTRIBUTING.md`](CONTRIBUTING.md)).

## Reporting a vulnerability

Please don't open a public issue or pull request for a vulnerability. Disclosure before a fix exists puts
people at risk. Report it privately instead, through GitHub's [private vulnerability reporting][report] (the
Report a vulnerability button on the repository's Security tab) or by email to **dev@getknit.app**.
Include:

- what the issue is, and what it lets an attacker do;
- the steps to reproduce it, or a proof of concept;
- the affected commit.

Please allow reasonable time for a fix before disclosing publicly. This is a hobby project with no
acknowledgement or remediation deadline, but every genuine report is read.

[report]: https://github.com/getknit/knit-ios/security/advisories/new

## Known limits

These are deliberate trade-offs, documented here so nobody has to discover them. They are out of scope for
reports:

- **The Nearby room is not encrypted.** It has no fixed set of recipients, so posts, and the delivery ticks
  and reactions that go with them, travel in the clear, a location you post there included. A mention there
  carries the mentioned person's Knit identity, which anyone in range can read. Posts are signed, so they can't
  be forged.
- **Forward secrecy needs both phones up to date.** Direct and group messages between phones running Knit for
  iPhone or Knit for Android 2.3 and later use Knit's epoch ratchet: each conversation moves to fresh keys
  after a day of use or 200 messages, and deletes the old ones once nothing needs them. The delivery ticks and
  reactions that go with those messages are sealed too, except a reaction Knit can't seal yet, such as one
  sent before it holds the other phone's key, which goes in the clear. A delivery tick for a group message
  from someone who added you or put you in a group goes in the clear too, until you add them back or accept a
  group they're in. With a phone on an older version, and in a group that includes one, messages fall back to
  Knit's static-key scheme (v1): whoever later obtains your identity key can read every v1 message sent to it,
  and those messages' ticks and reactions travel in the clear. The same goes for direct messages you send
  someone you added by their link or code, until their phone's profile reaches yours: those use v1, and stay
  v1.
- **Forward secrecy covers what was recorded off the air, not the phone itself.** Someone holding your
  unlocked phone can read the messages stored on it, and each conversation keeps its newest few keys there,
  which open the messages sealed under them. A conversation's first messages, and those after a reset, are
  sealed to a signed prekey before your phone answers. Knit rotates that prekey weekly and keeps the last five,
  so for about five weeks whoever takes your phone's keys can open those messages too.
- **Post-quantum protection for direct messages is built but not yet on.** This version carries it, and a future
  release turns it on; until then, direct message sessions stay classical. Once it's on, when both phones run a
  version that carries it and every iPhone among them runs iOS 26 or later, a direct message session's keys come from
  X25519 and ML-KEM-1024 together, so someone who records those messages can't read them later with a quantum
  computer. Existing sessions between such phones will switch over on their own. Each phone will also publish an
  ML-DSA-87 identity key, and once a peer has pinned it and accepted you, that peer refuses to fall back to classical
  keys with you. A phone whose identity already published post-quantum keys, or pinned a peer's, on a developer build
  keeps using them. What it won't cover:
  - an iPhone on iOS 18 to 25, which includes every iPhone XS, XS Max and XR. Its sessions stay classical, and so
    does every group it's in, since group keys travel through those sessions;
  - a group's messages until the group's key next changes after every member's session has switched over. Group
    keys change at least once a day or every 200 messages, and messages sent under an earlier key stay classical;
  - a group that includes a phone on an older version of Knit, which uses Knit's static-key scheme;
  - messages sent before the other phone's post-quantum keys first reach yours, or before a session switches over.
    Someone who blocks those keys can keep a pair classical;
  - a chat neither of you has written in for a week, until one of you next sends;
  - with someone you haven't accepted, nothing stops a fallback to classical keys until you accept them or write back;
  - the Bluetooth link's own encryption, though a message crossing a link stays covered.

  Messages are still signed with Ed25519, so someone with a quantum computer could forge one. To fetch a contact's
  post-quantum keys, your phone may ask phones nearby for them, which tells those phones whose keys you want. Knit for
  iPhone keeps no backups and sends nothing over LoRa, so Knit for Android's limits on its backup recovery key and on
  its LoRa copy of a message don't apply here.
- **Typing indicators are not encrypted.** They go only to phones linked directly to yours, and no phone passes them
  on. In a direct message that means the other person's phone alone; in Nearby or a group, every phone linked to yours,
  and a group's indicator says which group it's for.
- **Bluetooth links are encrypted between up-to-date phones.** A link between two phones on this version, or
  on the matching Knit for Android update, is encrypted, so a listener nearby sees only how much crosses it and
  when. A link with an older Android phone isn't, and a listener on it reads your Knit ID. Your phone's
  Bluetooth signal shows a tag in place of that ID, which changes every 15 minutes while Knit is open and the next
  time Knit wakes in the background. Any phone that connects still learns who it is, and your contacts' phones
  recognize the tag. Trust still comes from the signature Knit checks on every frame it
  acts on, and from end-to-end encryption on direct and group messages.
- **Direct messages flood the mesh.** Only the recipient can open one, but relaying phones can see who is
  writing to whom, and how often.
- **Adding someone shows relays the add until they add you back.** When you add someone by their link or by
  scanning their code, your phone sends them a sealed request to add you back, as a direct message. It sends
  it again every 20 hours until their phone answers. Their phone can answer once they add you back or accept a
  group you're both in, and also when it confirms delivery of a direct message you sent them, even if they
  haven't added you yet. A delivery tick for one of your Nearby posts or group messages doesn't count as an
  answer. Relaying phones can't read the request, but they can see who it's from and who it's to, so a scan
  shows that two people met, and when.
- **Group messages travel with their group's name, photo and member list in the clear,** so relaying phones can
  see who is in a group, what it is called, what its photo shows and how often each member writes.
- **Leaving a group takes effect as word of it spreads.** Each member's phone stops sealing messages to you
  once your signed leave reaches it. Phones carry the leave for up to a day, so a member who stays out of
  reach for longer keeps sealing their messages to you.
- **A group message reaches the members whose keys the sender holds.** A member whose profile a sender's phone
  has not seen yet is skipped for that message. Knit for iPhone then asks for their key, so a later message
  can reach them.
- **Keys are trusted on first sight.** Someone relaying a substituted key before your first contact with a
  person is detectable by comparing safety numbers or scanning each other's code, not prevented.
- **A full phone's choice of what to drop can be steered.** Your phone carries messages for other people, and
  once it holds as many as it can, it makes room by dropping one sent by whoever it carries the most from,
  preferring a message nearby phones say they already hold. A nearby phone with proven identities of its own can steer
  that choice to a particular message, even the newest. It can't make your phone drop more, or drop from
  someone it carries fewer messages from.
- **A link preview tells the site when you typed its link.** With Link previews on, Knit fetches a page while
  its link sits in your draft, before you tap Send, so the site sees your IP address and the time, even if you
  delete the link and never send it. A link made to track whoever opens it tracks a preview the same way. A
  preview posted in Nearby shows everyone in range which page it was.
- **A preview can reach your local network.** Knit fetches a preview only from a site whose name resolves to
  public addresses, but iOS looks the name up again when it connects, so a site that changes its answer in
  between can send the fetch's request to an address on your local network, or two if that address answers that
  it wants a password. No password goes with them, and their reply never reaches a card.
- **An Internet relay can tell which phones talk to each other** (TestFlight beta only). When you turn on
  Internet relays in Settings and you're out of Bluetooth range, your direct messages go through a relay the
  Knit project runs. The relay can't read them, and it keeps each sealed copy for up to 48 hours. It sees your
  phone's IP address every time Knit connects, which includes occasional connections while Knit is closed.
  Your phone and your contact's phone fetch a conversation under the same ID, so the relay can tell which
  phones talk to each other and how often. Your phone asks for the same IDs from whatever network it's on, so
  the relay can also link its IP addresses over time into a rough history of where it connected from. A relay
  you add from an invite sees the same, and whoever runs it sets their own rules. Only direct messages use a
  relay, never Nearby or group messages, and relays stay off until you turn them on.

Anything beyond these is in scope and welcome: key handling and storage, the crypto envelope, signature
verification, the CBOR and link-record parsers, and memory safety in the radio code.
