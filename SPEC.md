# HopCell specification

Version 0.9 (draft), 2026-12-26

HopCell adds long-range WiFi (HaLow) to an existing MeshCore network. It gives clients live push-to-talk voice and a fast local connection.

- **HaLow** (802.11ah) connects clients to towers. It carries **live voice and text**.
- **LoRa with MeshCore** joins towers and repeaters over long distances. It carries **text only**.
- **Clients use HaLow whenever a tower is in range, and fall back to MeshCore over their own LoRa radio when it isn't.** Either way, each person texts under **their own MeshCore name**.

People use it through the **HopCell app** on their phone, connected by Bluetooth to a **pocket radio** they carry. The app does everything a MeshCore app does and adds a talk button. Ordinary MeshCore users change nothing.

It needs no internet, cellular service, ordinary WiFi network or central hub.

**Status of the numbers:** range, capacity and delay are estimates until the radio tests (M1) and simulator (M2) confirm them.

## 1. Fixed decisions

1. HopCell has three pieces of software: **app**, **pocket radio firmware** and **tower firmware**. Every tower runs the same image and has the same role. In this document, a **client** is a pocket radio together with its app.
2. **Towers connect clients over HaLow and pass their text into MeshCore over LoRa.** Voice stays on HaLow.
3. **Each client is its own MeshCore node**, with its own key, name and private messages. A tower passes on a client's packets unchanged and never puts its own name on them.
4. **Clients prefer HaLow, with LoRa as the fallback.** People with ordinary MeshCore devices keep using LoRa and lose nothing.
5. **No existing repeater has to change.** An owner may choose to turn theirs into a tower (4.3).
6. Clients never relay voice or text for others. The one exception is passing on signed network notices (5.9).
7. All voice is push-to-talk. There are no phone-style calls: only one person talks at a time.
8. **Voice never goes over the MeshCore channel.** A 10-second message would take about 6-7 seconds of its shared airtime at every hop.
9. Every client has a **Public** voice group, selected by default.
10. Talking requires registration. Unregistered clients can listen to Public, make emergency calls and request access.
11. The network owner controls voice registration and permission levels. Registration can be removed. **HopCell can't control who uses MeshCore.**
12. A new tower either joins an existing network with approval or creates its own.
13. Every device has a unique identity.
14. A new tower joins on probation, and its installer can be made an **Operator**, a step below Admin. Promotion is never automatic. This is added after version 1.
15. **Long-range voice messages** of up to 10 seconds, one-to-one, are added after version 1 on HopCell's own LoRa channels (section 10).
16. **The app matches the MeshCore app's features** (6.6), under HopCell's own name, icon and artwork. Android comes first, then iPhone.
17. **The pocket radio also works with ordinary MeshCore apps**, for text only.
18. **Emergency text never depends on the phone.** The pocket radio has its own emergency button and GPS.
19. **Version 1** is 3-5 towers and the Android app, with everything in this document except what is marked "after version 1". The design target stays at 100 towers and 100 clients.

A **cluster** is a set of towers joined by HaLow links. A tower with no HaLow neighbour is a cluster of one.

Not included: connecting ordinary phones over cellular, web browsing, both-ways-at-once calls, live voice between clusters, and calling 911.

## 2. Hardware

| Device | HaLow radio | LoRa radio | Other parts |
|---|---|---|---|
| Pocket radio | 1 module, about 23 dBm | 1 x SX1262, running MeshCore | ESP32-S3 with Bluetooth LE, talk button, emergency button, status lights, buzzer, battery, GPS |
| Tower | 1 module, about 27 dBm | 1 radio on the local MeshCore channel, built in or a connected MeshCore repeater (4.3) | Processor (question 2), a 6 dBi HaLow antenna, a LoRa antenna, a filter for each radio, backup power; GPS optional |

- **The phone supplies the screen, microphone, speaker and voice processing.** The pocket radio needs none of these.
- A standalone handheld with its own screen, microphone and speaker is a later option, after version 1.
- A tower can go anywhere with power and a good view, including beside a MeshCore repeater.
- **HaLow and LoRa share a band and can deafen each other.** A tower near a repeater needs antenna spacing and a filter. M1c measures how much. **If a tower makes a repeater worse, it moves or turns its power down.** The repeater was there first.
- **A client uses one long-range radio at a time.** Its LoRa radio sleeps while HaLow is connected, which saves battery and avoids interference between the two. It wakes when HaLow is lost. Bluetooth to the phone stays on.
- **Ordinary MeshCore devices have no HaLow radio.** Their owners need a HopCell pocket radio to use voice. Until then they can text HopCell users as usual.
- One HaLow radio may not be able to serve clients and link to other towers at once. If not, linked towers need a second HaLow module (question 1).
- The exact boards and modules are **not chosen yet**.

## 3. Radio

### 3.1 Rules that shape the design

From ISED **RSS-247 Issue 4**, section 6, for 902-928 MHz:

| | Frequency hopping | Digital (wide, fixed channel) |
|---|---|---|
| Bandwidth | 500 kHz maximum (20 dB) | 500 kHz minimum (6 dB) |
| Channels | 50+, or 25+ if each is 250 kHz or wider | no minimum |
| Time per channel | 0.4 s in 20 s (0.4 s in 10 s if 250 kHz or wider) | no limit |
| Power, conducted / radiated | 1 W / 4 W with 50+ channels; 0.25 W / 1 W with fewer | 1 W / 4 W |
| Power density | - | 8 dBm per 3 kHz |

- HopCell's HaLow radio uses the digital (wide, fixed channel) rules. It does no frequency hopping.
- There is no extra allowance for directional antennas in this band. Radiated power must stay within 4 W (36 dBm).
- **MeshCore settings** are not HopCell's to choose. See question 4 about how its narrow channel fits these rules.
- **HaLow towers:** 27 dBm with a 6 dBi antenna is 33 dBm radiated, or about 2 dBm per 3 kHz over 1 MHz.
- **A module's certification may cover only certain antennas.** At least one HaLow module is certified for Canada with a 1 dBi antenna. A 6 dBi antenna may need new testing.

### 3.2 Channels

| Radio | Channels | Use |
|---|---|---|
| HaLow | 8 channels, 1 MHz wide, centred at 920.5 to 927.5 MHz | Voice, one channel per cluster |
| LoRa | The local MeshCore channel, 909.000 MHz here | Text between towers, repeaters and clients out of HaLow range, using that network's settings |

- All towers in a cluster share one HaLow channel. Neighbouring clusters pick different ones.
- HaLow stays at least 11 MHz above the local MeshCore channel, so filters can separate them.
- MeshCore's frequency and settings must match the local network exactly, or clients can't join it. They are a client setting, so HopCell works in areas that use another channel.
- Check that the chosen HaLow module allows these channels in Canada.
- HaLow starts at 1 MHz wide because that reaches furthest. Each doubling of width costs about 3 dB. Wider channels are an option for towers close together, after version 1.

### 3.3 Being a good MeshCore neighbour

The MeshCore channel belongs to everyone using it. HopCell clients and towers:

- behave as standard nodes. Clients don't repeat, and **towers don't repeat other people's traffic unless they replace a repeater**. A hundred extra repeaters would crowd the channel
- send only what a person writes, emergency messages, MeshCore's normal announcements and rare signed notices (5.9)
- never send voice, location updates or status automatically

### 3.4 Voice format

Live voice uses Codec2 at 1600 bps, in packets covering 240 ms.

| Field | Bytes |
|---|---|
| Header | 8 |
| Voice | 48 |
| End-to-end tag | 8 |
| Hop tag | 4 |
| **Total** | **68** |

- The header is type 1, source 2, call number 2, counter 3. The destination is given when the call starts.
- The **end-to-end tag** lets the receiving client check the talker (private and one-to-one voice). The **hop tag** lets the next radio check the sender before relaying (5.8).
- HaLow resends lost packets itself. What is still missing in live voice is faded over.
- The app does the Codec2 work and passes finished voice packets over Bluetooth. The pocket radio holds the keys and does the encryption.
- Clearer live voice at about 16 kbps is possible after version 1, but cuts the number of calls to about a third (9.3).

## 4. Tower network

### 4.1 Clusters over HaLow

- Towers in HaLow range of each other link up and form a cluster. A link needs 10 dB of spare signal.
- Live voice should cross **3 tower links or fewer. 5 is the limit.**
- Each tower measures how busy the HaLow channel is. New live calls are refused with "busy" once voice would use more than half of the channel's time. Emergency calls are never refused; the lowest-priority call is dropped instead.
- If two clusters come into HaLow range, they move to one channel when no call is active.
- **There is no live voice between clusters.** They are joined for text only, through MeshCore.

### 4.2 Routing and upkeep

- **Finding neighbours:** towers hear each other's HaLow beacons, check each other's passes, then measure the link.
- **Routing:** each tower shares its link qualities with its cluster. All compute the route with the least total airtime, counting expected resends.
- **Failure:** a neighbour is lost after three missed keepalives. Towers recompute and move active calls.
- **Client list:** each tower knows which clients are connected in its cluster. The newest connection wins.
- **Joining clients** choose the tower with the best signal in both directions, and roam when another is clearly better for several checks.
- **Time:** devices need the correct date to check passes. Towers get it from GPS, a neighbour, or an admin's client.

### 4.3 Passing text between HaLow and MeshCore

MeshCore already has a bridge feature that passes whole packets, unchanged, between two repeaters over a serial cable or ESP-NOW. HopCell adds HaLow as another way to do this.

1. The client builds a normal MeshCore packet, encrypted and signed with its own key where MeshCore does so.
2. Over HaLow it hands the packet to its tower.
3. The tower sends the packet over LoRa **unchanged**. Only the client's own tower does this, so it goes out once.
4. In the other direction, the tower passes MeshCore packets it hears to its HaLow clients.
5. Both sides remember recent packets and drop duplicates.

- **Inside a cluster**, a private message is tried over HaLow first and uses no LoRa airtime if it is confirmed. Channel messages also go out over LoRa, so ordinary MeshCore users see them.
- If the tower's LoRa side fails, the client is told and switches to its own LoRa radio.
- Towers can't read private messages.

**Three ways to build a tower**

| Type | How | Effect on MeshCore |
|---|---|---|
| **New tower** (default) | Own LoRa radio that only passes its clients' packets | Doesn't repeat, so adds little traffic |
| **Attached to a repeater** | HaLow box wired to a repeater's serial port. The repeater needs MeshCore's bridge build, with its owner's agreement | Repeater keeps working as before |
| **Combined repeater** | One device with HaLow and MeshCore repeater functions | Replaces a repeater, with its owner's agreement |

## 5. Identity and registration

### 5.1 Unique identity

- On first start, each pocket radio or tower generates its own signing key pair (Ed25519) using the hardware random generator. **The identity lives in the radio, not the phone**, as with MeshCore, so changing phones doesn't change who you are. MeshCore identities also use Ed25519, so a client should use **one key for both**. That links a person's voice and text contact automatically. M4 must confirm this is safe and works; if not, the client keeps two keys and signs one with the other.
- **Permanent ID:** the first 16 bytes of the SHA-256 of its public key. An accidental duplicate is practically impossible.
- **Short number:** assigned at registration and used on air. Admins get separate number ranges so two can't issue the same one while disconnected. Towers reject duplicates.
- Copying a device means extracting its secret key. Turn on the chip's secure boot and flash encryption. If one ID appears at two distant towers at once, both are flagged to admins.

### 5.2 Owner and admins

- Creating a network generates its **owner key**, which defines the network. Every tower holds only the public half.
- The owner key must be kept off the towers, with an offline backup. If it is lost, no new admins can be appointed.
- The owner signs admin passes. Admins sign client and tower passes.

### 5.3 Permission levels

| Level | Public Local | Public Area | Public Cluster | Manage devices |
|---|---|---|---|---|
| Unregistered | listen | listen | listen | no |
| User | talk | listen | listen | no |
| Announcer | talk | talk | listen | no |
| Broadcaster | talk | talk | talk | no |
| Operator | talk | talk | listen | own tower only (5.7) |
| Admin | talk | talk | talk | yes |

Towers check the level on every talk request. The client firmware is never trusted to enforce it.

### 5.4 Requesting access

1. The user picks **Request access** and enters a name and note.
2. The client sends these with its public key. Its secret key never leaves the device.
3. Towers in the cluster deliver the request to the owner and admins, and hold it if none are connected (up to 7 days). An admin elsewhere can be shown the request in person, or sent the code by text.
4. Both screens show the same 10-character code, derived from the client's public key. The admin compares it in person or by phone.
5. The admin approves with a level, declines, or blocks.
6. The client receives a signed **pass**: permanent ID, short number, name, level, issue date, expiry date, network ID.

Limits: one open request per device, and at most 5 new requests per tower per hour.

### 5.5 Removal

- The owner or an admin signs a removal, which spreads to all towers in the cluster. Other clusters receive it as a signed notice (5.9).
- Towers then refuse the device. Passes also expire after one year unless renewed.
- Private groups it belonged to get new voice keys and a new MeshCore channel.
- A removed device can still hear Public and can physically transmit. Towers ignore it. **It can still use MeshCore**; people can block it on their own clients.

### 5.6 Towers

- **Join:** same request process, approved by the owner or an admin. Once 5.7 is in use, the tower starts on probation.
- **Create:** the installer becomes owner of a new, separate network.
- Removing a tower works like removing a client.

### 5.7 Operators and tower probation

Added after version 1. Until then, an approved tower is a full tower and only the owner and admins manage devices.

The **person** and the **tower** have separate statuses.

**Operator (the person who runs a tower)**

| Can | Can't |
|---|---|
| Change their own tower's name, location, power (within limits) and radio settings | Change any other tower |
| Restart or update it, and see its health and traffic counts | Hear or read private calls |
| See access requests made through their tower and recommend approve or decline | Approve requests, or change anyone's level |
| Block a disruptive client on their own tower for up to 24 hours; admins are notified | Remove a device from the network |
| | Approve towers or appoint operators or admins |

A temporary block never stops emergency calls. An admin can grant an operator Cluster talk range separately.

**Tower on probation**

- It serves clients and relays calls normally, so it can be judged on real use.
- Routes prefer full towers when a similar one exists.
- It can't be a call referee unless no full tower is available, and doesn't store pending access requests for others.
- Admins see its uptime, packet loss, link quality, clock accuracy and any complaints.

**Promotion**

| Step | Decided by |
|---|---|
| Tower: probation to full | Owner or an admin, after a review (suggested after 30 days) |
| Person: Operator to Admin | Owner only |

Either can happen without the other. If nobody reviews it, the tower stays on probation. The owner or an admin can end an operator's status or remove the tower at any time; only the owner can demote an admin.

### 5.8 Hop keys

- When a client joins a tower, each checks the other's pass and they agree a **session key** (X25519). Neighbouring towers do the same. MeshCore text uses MeshCore's own encryption instead.
- Every packet sent to a tower carries a hop tag made with that key. The tower drops packets that fail, then adds a new tag for the next hop.
- **HaLow's own WiFi password is not relied on.** Any HopCell device may connect to a tower's HaLow, and HopCell's passes decide what it can do. **Text needs no pass:** a tower passes MeshCore packets for any connected device, within a rate limit, because the same person could send them by LoRa anyway.
- For broadcasts to clients, the tower uses a **tower key** given to its registered clients. Any of them could misuse it to forge a broadcast nearby, but towers would not relay the forgery.
- Unregistered clients also agree a session key, tied only to their device ID. It allows access requests and emergency calls, nothing else.
- Emergency calls from unregistered clients are marked "Unregistered".
- The hop tag is only 4 bytes to save airtime. Towers drop a sender after repeated failures.

### 5.9 Signed notices between clusters

Clusters share no HaLow link, so changes such as removals must be carried between them.

- A notice is small and signed by the owner or an admin. It can't be forged or altered, so it doesn't matter who carries it.
- **By client:** each client keeps recent notices and gives them to any tower it connects to.
- **By MeshCore:** an admin can also send a notice on the network's private MeshCore channel. Towers and clients that hear it use it.
- New passes need no notice. Any tower can check a pass using the owner's public key and the admin's pass.
- Until a notice arrives, a removed device can still talk in a cluster that hasn't heard. Passes also expire after one year.

## 6. Voice and text

### 6.1 What you can do from where

| Who you are talking to | In your cluster | Anywhere else MeshCore reaches |
|---|---|---|
| One person | Live voice and text | Text |
| Private group | Live voice and text | Text |
| Public | Live voice and text | Text |

The client shows **Live** or **Text only** before the user presses the button. It also shows whether it is connected by **HaLow** or **LoRa**. Text works on both, so it carries on when towers are down.

### 6.2 Live push-to-talk

1. The user holds the talk button, in the app or on the pocket radio, and the client sends a talk request.
2. The tower checks the pass, level, limits and how busy the channel is.
3. The call's **referee** grants the floor to one talker.
4. The client beeps and the user talks.
5. Releasing the button frees the floor.

Goal: beep within 0.5 seconds inside a cluster, with the app open.

**Referee:** for each live call, the towers with members choose one of themselves by a fixed calculation, so all reach the same answer. If it fails, the next in order takes over. If a cluster splits, each part has its own referee; on rejoining, the first in order keeps the role. A group with members in several clusters has a separate live conversation in each.

| | One-to-one | Private group | Public |
|---|---|---|---|
| Encryption | Key shared by two devices | Group key | Published key, not private |
| Talk limit | 60 s | 60 s | 30 s, then 5 s pause |
| Not reachable | "Text only" | Continues without them | - |

- Late joiners hear the current talker within a second or so.
- The talker's name or number is shown.
- Private and one-to-one voice is encrypted from client to client. Towers can see who is calling, but not the content.
- The group creator distributes its key, encrypted to each member.

### 6.3 Text messages over MeshCore

- **Path:** HaLow to the tower when in range, otherwise the client's own LoRa radio. The switch is automatic and the person's name, contacts and messages stay the same.
- Texts are ordinary MeshCore messages **under that person's own MeshCore name**, whichever path they take.
- **One-to-one:** MeshCore private messages, with its own encryption and delivery confirmation.
- **Private groups:** each HopCell group has a matching private MeshCore channel. Members get both keys together.
- **Public:** the local MeshCore Public channel, shared with everyone on that network. The screen shows **"Public - not private"**.
- Messages are limited to about 133 characters.
- HopCell levels don't apply to text. MeshCore gives no message priority over another, but a tower sends its own clients' emergency texts first.
- In MeshCore channels, a sender's name isn't proven: anyone with the channel key can use any name. Private messages don't have this weakness in the same way, so use them when identity matters.
- **Messages for people who are offline:** see 6.7.

### 6.4 Public voice ranges

| Range | Reaches |
|---|---|
| **Local** (default) | Your tower and its direct HaLow neighbours |
| **Area** | Towers within 3 HaLow links |
| **Cluster** | Every tower in your cluster |

Every tower in range must repeat Public voice on the same channel, so wide ranges are expensive. Only one Cluster talker is allowed at a time. Public can be muted but not deleted.

### 6.5 Voice priority

1. Emergency, registered
2. Emergency, unregistered
3. One-to-one
4. Private group
5. Public

Users may swap 3 and 4 for what they hear. A higher-priority call can end a lower one.

### 6.6 The HopCell app

**Starting point:** build on [MeshCore Open](https://github.com/zjs81/meshcore-open), an open-source MeshCore app (MIT licence, made with Flutter for Android, iPhone and computers). The official MeshCore app doesn't appear to be open source, so its code, artwork and text are not copied.

**Connection:** the pocket radio speaks MeshCore's standard app protocol over Bluetooth for text and settings. Voice uses a separate Bluetooth service that other apps ignore. That is why ordinary MeshCore apps also work with it. Only one app can be connected at a time.

**Main tabs:** Chats, Contacts, Channels, **Talk**, Map, Tools and Settings. Someone who knows the MeshCore app should feel at home.

**Matching features**

"Base" means MeshCore Open lists it already. "Add" means HopCell must build or finish it. Both need checking against the code.

| Area | Features | Status |
|---|---|---|
| Messages | Private messages, delivery status, retries, replies, reactions, unread counts | Base |
| | Search, drafts, quick messages, @mentions | Add |
| Channels | Public, hashtag and private channels, mute, regions | Base |
| | Share by QR code or link, blocked senders, auto-delete after a set time | Add |
| Contacts | Contact list, groups, node discovery, manual path, path view | Base |
| | Favourites, auto-add rules, add by QR code or link, manual announcements to nearby or the whole mesh | Add |
| Map | Live node map with filters, shared locations, **offline maps** | Base |
| | Line of sight between two points, antenna coverage, path trace on the map, sharing to the internet map | Add |
| Repeaters and room servers | Log in, status, settings, command line, remote management | Base |
| | Guest access, neighbour list, access lists | Add |
| Tools | Signal quality tracking, battery | Base |
| | Noise floor, received packet log, ping, sensor readings | Add |
| Settings | Radio settings and power, languages, themes, notifications | Base |
| | Export and import settings and contacts, several pocket radios | Add |

**HopCell additions**

- **Talk tab:** a large push-to-talk button, who is talking, and who can hear you.
- **Talk button in each chat**, shown when that person or group can be reached live.
- **Live or Text only** beside every contact, and HaLow or LoRa at the top of the screen.
- **Map layers:** HopCell towers, links between them, and places where you have had HaLow signal.
- **Access:** request access, show your code, and see your level. Admins approve, decline and remove people here.
- **Tower owners:** health, traffic and settings for their own tower.
- **Emergency** screen (section 7).

**Rules**

- All HopCell features are free to use, including remote management.
- Everything except online maps and the internet map works with no internet.
- **Location is private by default.** The app shares your position only when you choose to. Sending it to the internet map, or checking heights online for line of sight, asks first.
- The pocket radio keeps recent unread texts while the phone is away, and the app collects them when it reconnects.
- **Phone locked:** the pocket radio's talk button must work while the app is in the background. Android allows this with a permanent notification. iPhone is stricter, so it needs its own test before the iPhone version is promised.
- Live voice plays through the phone's speaker, or a headset if connected. A phone call always interrupts it.

### 6.7 Holding messages for offline people

Towers keep texts for their own clients who are out of reach, and deliver them later. A modified MeshCore repeater firmware already does something similar.

- **Who:** registered clients that have connected to that tower in the last 7 days. The client can turn this off.
- **What:** private messages and the client's private groups. Public messages are not held.
- **How long:** 24 hours by default, and up to 500 messages per tower. The oldest are dropped first.
- **Delivery:** over HaLow when the client reconnects. Held messages are never resent over LoRa, so they add no traffic to the MeshCore channel.
- **Inside a cluster,** towers pass held messages over HaLow to whichever tower the client connects to next.
- **Privacy:** messages stay encrypted, so the tower can't read them. They are kept in memory only and are lost if the tower restarts.
- A MeshCore private message names its receiver by only one byte, so a tower also holds some meant for other people. The client discards what it can't decrypt.
- The sender sees **"Not confirmed"** until the message arrives. Confirmation may come too late for their app to show it, so a message marked failed can still arrive.
- Emergency texts are held too, but are shown with the time they were sent.
- **Limit:** a tower can only hold what it hears. This makes delivery more likely, not certain.

## 7. Emergency calls

- Hold the emergency button for 3 seconds, on the pocket radio or in the app.
- **Without the phone,** the pocket radio still sends the emergency text and its GPS location, and shows by light and buzzer when someone confirms. Live voice needs the phone, because it has the microphone.
- **By MeshCore:** the client sends an emergency text with its name, and location if available, as a private message to each chosen responder. It repeats until someone confirms, up to 5 times. It goes by HaLow and by the client's own LoRa radio, so it works without a tower, but **MeshCore gives it no priority and delivery isn't guaranteed**.
- **By HaLow:** if a tower is in range, voice is live and reaches nearby towers, admins and chosen responders. A responder can extend it to the whole cluster.
- The screen shows separately whether the text was confirmed and whether anyone is hearing the voice.
- A client needs at least one responder saved as a MeshCore contact. It warns the user if there is none.
- Unregistered voice calls are marked **"Unregistered"**. Their content, including location, is not private.
- Unregistered voice limits: 30 s talk, then 5 s pause. After 3 turns, a responder must keep the call open. Limits also apply per tower, because wiping a device gives it a new ID.
- Admins can block repeat abusers from voice.
- **The emergency screen must say: "This does not call 911."** Each network should have at least two responders.

## 8. Security summary

| Threat | Protection | What remains |
|---|---|---|
| Modified client seeks more range | Towers enforce levels | - |
| Cloned device | Secret key, locked storage, duplicate alert | Skilled physical attack |
| Stolen tower | No owner key on it; remove its pass | It can disrupt its cluster until removed. It can't read private messages |
| Recorded transmissions replayed | Counters and session keys | - |
| Fake Public traffic near a listener | Towers check a hop tag before relaying (5.8) | A direct forged broadcast using the published key is possible |
| Removed person keeps talking elsewhere | Signed notices, yearly expiry | A distant cluster may hear late |
| Stranger connects to a pocket radio | Bluetooth pairing with a PIN | Someone holding both your radio and its PIN |
| Lost pocket radio | Remove its pass; it holds no message history beyond unread texts | It could be used until removed |
| Forged or unwanted text | MeshCore's own protection; blocking on the client | HopCell can't enforce its rules on MeshCore |
| Jamming | Voice and text use different parts of the band | Can't be fully prevented |

Voice encryption: X25519 key agreement and ChaCha20-Poly1305, using an existing, reviewed library. On-air tags are shortened to 8 bytes end to end and 4 bytes per hop.

## 9. Planning target: 100 towers, 100 clients

### 9.1 What a working network looks like

Measured from one radio on an existing regional mesh, over the 7 days to 2026-12-26:

| Item | Measured |
|---|---|
| Repeaters heard | 326 (282 in the last 24 hours) |
| Clients heard | 209 (140 in the last 24 hours); undercounted, since clients announce themselves less often |
| Distance to nearest repeater, from a repeater | 1.2 km typical; 6 km or more for the most isolated 10% |
| Distance to nearest repeater, from a client | 0.4 km typical; 2.6 km or more for the farthest 10% |
| Other repeaters within 10 km | 13 typical, 44 at most |
| Repeaters a public message passes through | 4 typical; 84% take 6 or fewer; 3% take 10 or more (since 2026-10-03) |

Distances use the 304 repeaters and 104 clients that share a believable position. Some positions may be approximate.

What this tells us:

- **About one tower per client is realistic**, so the 100/100 target stays.
- **Towers cluster.** This suits HaLow voice inside the clusters, with MeshCore text between them.
- **MeshCore already joins the region for text**, so HopCell only needs to connect to it.
- **HaLow reaches 67-80% of clients at best** (9.2), so the LoRa fallback is needed.
- **The layout doesn't prove HaLow's range.** Its links were made with LoRa, which reaches much further.

### 9.2 Simulated live voice reach

Simulated on 2026-12-26 using those positions and three terrain assumptions, tuned to roughly match that network's hop counts. Links need 10 dB of spare signal.

| | 100 towers | All 304 towers |
|---|---|---|
| Clients with live voice (HaLow) | 67-80% | 67-80% |
| Two random clients who can talk live | 2-6% | 3-8% |
| Clients a typical user can reach live | 3-5 | 3-9 |
| Clusters of 2 or more towers | 6-9 | 24-32 |
| Towers on their own | 15-18 | 54-94 |

- The 100 towers were chosen for HaLow reach. Text reach is whatever the local MeshCore network gives each client, and isn't simulated here.
- There is no real terrain in this model, and antennas are assumed. Treat it as a comparison, not a coverage promise.

### 9.3 Live calls at once

For all towers that can hear each other on one HaLow channel. The low figure is for weak links, the high one for good links.

| Tower links crossed | Basic voice (version 1) | Clearer voice, 16 kbps |
|---|---|---|
| 0 (same tower) | 11-17 | 3-6 |
| 1 | 7-11 | 2-4 |
| 2 | 5-8 | 1-3 |
| 3 | 4-7 | 1-2 |
| 5 | 3-5 | 0-1 |

Assumes voice uses half of the channel's time. Group calls cost more, because every tower with a listener repeats the voice.

### 9.4 Design figures

| Item | Figure |
|---|---|
| Live voice delay | about 0.3-0.5 s up to 5 tower links (estimate) |
| Text delay | Set by MeshCore, typically 4 repeaters away from the measuring radio |
| Boards | 100 towers and 100 pocket radios, each with a HaLow module and a LoRa radio |

## 10. After version 1: long-range voice messages

One-to-one voice of up to 10 seconds, sent as a recording between clusters. It needs a second LoRa radio in the towers, on HopCell's own channels, never on the MeshCore channel. The design is kept here so the hardware can allow for it.

- **Channels:** 11 LoRa channels, 500 kHz wide, 902.4 to 908.4 MHz, 600 kHz apart: 1 calling channel (902.4) and 10 tower home channels.
- **Towers:** SX1262 with an amplifier, 29 dBm and a 6 dBi antenna. That is about 6.8 dBm per 3 kHz against the limit of 8, so it must be measured.
- **Clients:** within HaLow range they send recordings through the tower. A client using its own LoRa radio must leave the MeshCore channel for a few seconds and may miss texts.
- **Format:** Codec2 at 1200 bps, 92-byte packets covering 480 ms each, 21 packets for 10 seconds.

### 10.1 LoRa modes

| Mode | LoRa setting | Speed | One packet | 10 s voice message, per hop | Estimated sensitivity |
|---|---|---|---|---|---|
| **L5** | SF5 / 500 kHz | 62.5 kbps | 13.8 ms | 0.3 s | about -113 dBm |
| **L6** | SF6 / 500 kHz | 37.5 kbps | 23.8 ms | 0.5 s | about -116 dBm |
| **L7** | SF7 / 500 kHz | 21.9 kbps | 39.7 ms | 0.8 s | about -118 dBm |
| **L8** | SF8 / 500 kHz | 12.5 kbps | 71.8 ms | 1.5 s | about -121 dBm |
| **L9** | SF9 / 500 kHz | 7.0 kbps | 128.3 ms | 2.7 s | about -123 dBm |
| **L10** | SF10 / 500 kHz | 3.9 kbps | 236 ms | not allowed | about -126 dBm |

L10 is the **base mode**. Every device listens in L10 when idle, and beacons and requests use it. Faster modes are agreed for each transfer.

### 10.2 Sharing the LoRa channel

LoRa needs no time slots, so towers don't need GPS timing.

1. An idle tower listens on its home channel in L10. Its clients listen there too.
2. To send, a device checks that the receiver's home channel is quiet, then sends a short L10 request: who, how much, what priority.
3. The receiver answers with the fastest mode the signal allows, with 10 dB to spare where possible, or "wait".
4. The sender sends its packets in that mode, for **at most 1 second**, then stops and listens. Longer transfers continue in further turns, so other messages can get in between.
5. The receiver lists the missing packets, and only those are sent again.
6. With no answer, the sender waits a random time that grows with each try, and tries again. After 5 failed tries it picks another route.

Each tower sends an L10 beacon on the calling channel about every 30 seconds, at a slightly random time. It holds network, tower, home channel, HaLow channel, load, flags and a tag. New clients listen for beacons on the calling channel. Towers also listen there when they start up and briefly at random times, to find new neighbours.

### 10.3 Sending a voice message

1. The user holds the button and talks for **up to 10 seconds**. The client beeps at 8 seconds and stops at 10.
2. On release, the client sends the recording to its tower, over HaLow if in range, otherwise over LoRa.
3. Towers pass it along, using HaLow links where they exist and LoRa for the gaps. Missing pieces are resent, so it arrives complete.
4. The other client plays it once enough has arrived to play without gaps, and confirms. The sender sees "Delivered".

**Limits**

- **One message at a time per person.** The next can be sent once the last is delivered or has failed, and at least 10 seconds after it was sent.
- Voice messages may use at most **30% of a LoRa channel's time**, measured over 5 minutes. Above that, the client shows "Long range busy" and offers to send text.
- A message not delivered within 2 minutes to someone who is online is marked "Failed".
- If the person is offline, their last tower holds up to 3 voice messages for 7 days.

Expected delivery is about 4-8 seconds after release on a typical 4-tower route using LoRa throughout, and less when part of the route is HaLow. It takes longer when the channel is busy.

Emergency voice may use these messages to reach all admins and responders, ahead of everything else.

## 11. Build plan

| Step | Work | Done when |
|---|---|---|
| **M0** | Voice test on a PC: Codec2 1600 with 240 ms gaps at 0, 2, 5 and 10% loss | Speech is understandable; highest acceptable loss is known |
| **M0b** | **OpenMANET test.** Use its existing software on 3 supported boards to try HaLow push-to-talk before writing any firmware. Check first that each radio is certified for Canada and stays at its certified power | Real range, delay and voice quality are known over 1 and 2 links, on HopCell's 1 MHz channel plan if the software allows it; the choice in question 2 is made |
| **M1a** | **HaLow test, the riskiest part.** Client to tower, tower to tower, and both at once on one module. Reuse M0b results for tower to tower | It is known whether one module can do both, on which processor, and with what range and delay |
| **M1b** | Pass real MeshCore packets from a HaLow client through a tower's LoRa radio and back, then switch the client between HaLow and LoRa | Texts and confirmations work both ways under the client's own name; no duplicates; switching loses no messages |
| **M1c** | HaLow and LoRa on one tower, then beside your own MeshCore repeater, with filters | Loss on each radio while the other transmits is known; the repeater is not noticeably worse |
| **M1d** | Pocket radio with Bluetooth, HaLow and LoRa together, passing voice packets to a phone | No gaps in 10 minutes of voice; the current MeshCore app connects and texts normally |
| **M1e** | **LR2021 range test.** Two test boards using the chip's fast mode (FLRC), beside HaLow at the same places | Range and packet loss compared with HaLow at a similar speed; its LoRa mode texts normally with the local MeshCore network |
| **A1** | **App, stage 1:** build MeshCore Open, connect it to an ordinary MeshCore radio, check the "Base" list | Every "Base" feature is confirmed or moved to "Add" |
| **M2** | PC simulator of HaLow clusters using the real positions, terrain and M1 results | Live loss within the M0 limit over 3 links; call limits confirmed |
| **M3** | Live voice between two phones through one tower, using the Talk tab and the radio's button | Beep within 0.5 s; speech understood reliably; works with the Android phone locked; battery life measured |
| **M4** | One tower, 3-5 clients, registration, Public, matching MeshCore contacts and channels | Levels enforced; removal works; packets with a bad hop tag are dropped; one key for both networks is confirmed or replaced |
| **M5** | Three towers linked by HaLow, with roaming | Live calls recover within 5 s after one tower is unplugged |
| **M6** | Two separate clusters, and holding messages (6.7) | Text works between clusters; a removal made in one reaches the other as a signed notice; a client switched off for an hour gets its held messages on reconnecting, with no duplicates |
| **M7** | Private groups and emergency | All of sections 6 and 7 pass, including an emergency text with the phone switched off |
| **A2** | **App, stage 2:** everything on the "Add" list | Each feature is checked side by side with the current MeshCore app |
| **M8** | Outdoor pilot of version 1, 3-5 towers | Two weeks of use with logs reviewed; ordinary MeshCore users can text HopCell users normally; no complaints from the MeshCore network |
| **M9** | After version 1: iPhone app, standalone handheld, long-range voice messages (section 10), Operators, tower probation and promotion, clearer live voice, wider HaLow channels | Voice messages arrive within 15 s on 95% of 4-tower routes; Operator can't act outside their tower |

M0, M0b, M1e and A1 can run in parallel. The rest of M1 follows M0b. **A1 needs no new hardware**, only an ordinary MeshCore radio. **Don't order parts for more than a test set until M1a to M1e are finished.**

**If M1a fails:** use a second HaLow module on linked towers, or a small Linux computer. If neither works, each tower becomes its own cluster, with live voice on one tower and text everywhere else.

**If M1e goes well:** the pocket radio could use one LR2021 for both text and voice, replacing the HaLow module and the SX1262. Towers would then need one too. That is a redesign to decide on then, because:

- HopCell would have to write its own voice network: sharing the channel, joining towers, roaming and linking towers. HaLow already provides most of this.
- One chip can't listen for text and carry voice at the same time.
- The speeds with the best range are probably narrower than 500 kHz, so they would need channel hopping to meet the rules in 3.1.

**If M1b fails:** clients send all text by their own LoRa radio, and HaLow carries voice only. If the software can't share one processor, the client gets a second small one just for MeshCore. Either way, people keep their own names.

Node positions for M2 come from the mcIRC node database. Keep them out of anything published, since they include people's home locations.

## 12. Open questions

1. **Can one HaLow module serve clients and link to other towers at once?** Not confirmed. Morse Micro's 802.11s mesh is still beta on Linux, and its relay feature for small boards is alpha. M1a decides.
2. **Which processor and software for towers?** An ESP32-S3 is cheapest and uses the least power, but Morse Micro's ESP32 software is a pre-release. The alternative is a small Linux computer running **OpenMANET**, which already has HaLow links between towers and push-to-talk. It costs more, uses more power, and its GPL 3.0 licence means changes must be shared if the firmware is distributed. It has no MeshCore link, and no user registration was found. Phones reach it by ordinary WiFi; whether HaLow pocket radios can join it directly must be tested. M0b and M1a decide.
3. **Which boards and modules?** HaLow modules should be certified for Canada; some are listed as such, but the ones in the ESP32 guides read so far don't mention it.
4. **Regulatory check.** What do custom firmware, higher-gain antennas and two transmitters in one box need in Canada? Also ask which rule covers MeshCore's setup: its fixed 62.5 kHz channel is neither hopping nor 500 kHz wide, so it matches neither column in 3.1. HopCell clients would be transmitting that way too.
5. **Can MeshCore, HaLow and Bluetooth share one ESP32-S3?** The MeshCore and HaLow software are open source (MIT and Apache 2.0), but come from different build systems, and Bluetooth voice adds load. M1b and M1d decide.
6. **How long will the pocket radio's battery last?** Bluetooth and HaLow must stay connected. Measure in M3.
7. **Is one key for MeshCore and HopCell safe?** Have it reviewed before M4 finishes.
8. **How will MeshCore updates be followed?** Clients and towers must stay compatible as that network changes. Offer the HaLow bridge to the MeshCore project, so HopCell doesn't have to maintain its own copy.
9. **Will the local MeshCore community want this?** Ask before adding towers or changing repeaters. Also talk to MeshCore Open's authors about sharing improvements.
10. **Can Codec2 go in an iPhone app?** Its LGPL 2.1 licence sets conditions that are harder to meet in Apple's store. Android is simpler. Check before starting the iPhone version.
11. **Which map source?** Offline maps need a provider whose terms allow downloads. MeshCore Open uses Stadia Maps with a key.
12. **Could one LR2021 chip replace HaLow in the pocket radio?** On paper its fast mode reaches slightly farther than HaLow at similar speeds: about 133 dB of allowed signal loss at 260 kbps, against 129 dB for HaLow at 333 kbps, before antennas. No range test was found. M1e decides.

## 13. Sources

- Network distribution: mcIRC node database and Public channel log, one radio, read 2026-12-26.
- [ISED RSS-247 Issue 4](https://ised-isde.canada.ca/site/spectrum-management-telecommunications/en/devices-and-equipment/radio-equipment-standards/radio-standards-specifications-rss/rss-247-digital-transmission-systems-dtss-frequency-hopping-systems-fhss-and-licence-exempt-local)
- [Semtech SX1262](https://www.semtech.com/products/wireless-rf/lora-connect/SX1262). LoRa sensitivity is calculated with a 6 dB noise figure.
- [Codec2 source](https://raw.githubusercontent.com/drowe67/codec2/main/src/codec2.c)
- WiFi HaLow: [MM8108-M20 datasheet](https://docs.morsemicro.com/datasheets/mm8108-m20-preliminary-data-sheet), [mesh on ESP32-S3](https://community.morsemicro.com/t/can-i-create-a-mesh-network-using-an-esp32-s3-and-a-fgh100maamd/1734)
- HaLow software and modules: [Morse Micro for ESP32](https://components.espressif.com/components/morsemicro/halow), [OpenWrt release notes](https://docs.morsemicro.com/software-releases/openwrt-software-release-notes), [module list](https://morsemicro.com/products/modules)
- [MeshCore](https://github.com/meshcore-dev/MeshCore), its [packet format](https://raw.githubusercontent.com/meshcore-dev/MeshCore/main/docs/packet_format.md) and [bridge commands](https://raw.githubusercontent.com/meshcore-dev/MeshCore/main/docs/cli_commands.md)
- App: [MeshCore Open](https://github.com/zjs81/meshcore-open), [official MeshCore app listing](https://apps.apple.com/us/app/meshcore/id6742354151), [meshcore.js](https://github.com/meshcore-dev/meshcore.js)
- OpenMANET: [firmware](https://github.com/OpenMANET/firmware), [how its voice works](https://openmanet.github.io/docs/comms/how-it-works), [range tests](https://openmanet.github.io/docs/range-testing.html)
- LR2021: [Semtech](https://www.semtech.com/products/wireless-rf/lora-plus/lr2021), [MeshCore support](https://mesh101.com/news/post-33-lora-plus-family-complete/). The full datasheet hasn't been read.
- Holding messages: [modified MeshCore repeater](https://github.com/edotassi/MeshCore)
