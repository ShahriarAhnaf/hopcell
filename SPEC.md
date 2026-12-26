# HopCell specification

Version 0.5 (draft), 2026-12-26

HopCell is a push-to-talk voice and text network for low-cost 902-928 MHz radio boards. Clients connect to towers, and towers relay to each other directly by radio. It needs no internet, WiFi link or central hub.

**Status of the numbers:** airtimes are calculated from modem formulas. Range, capacity and delay are estimates until the radio test (M1) and simulator (M2) confirm them. Tower and client distribution comes from a working regional mesh (section 9). Only its layout is used, not its radio settings.

## 1. Fixed decisions

1. There are two firmwares: **client** and **tower**. Every tower runs the same image and has the same role.
2. Towers link directly to each other by radio.
3. Clients never relay for others.
4. **HopCell carries push-to-talk voice and text messages.** All voice is push-to-talk. There are no phone-style calls: only one person talks at a time. In this document, a "call" or "conversation" always means a push-to-talk exchange, whether with one person, a group, Public or in an emergency.
5. Every client has a **Public** group, selected by default.
6. Talking requires registration. Unregistered clients can listen to Public, make emergency calls and request access.
7. The network owner controls registration and permission levels. Registration can be removed.
8. A new tower either joins an existing network with approval or creates its own.
9. Every device has a unique identity.
10. HopCell uses both LoRa and GFSK. Traffic that stays on one tower uses fast GFSK (G200) whenever the signal allows, leaving the LoRa channels for distant clients and tower links. G200 is added after version 1.
11. A new tower joins on probation, and its installer can be made an **Operator**, a step below Admin. Promotion is never automatic. This is added after version 1.
12. **Version 1** is 3-5 towers using LoRa only, with **one radio per tower**, and with registration, text, Public, private groups, individual and emergency calls. The design target stays at 100 towers and 100 clients.

Not included: connecting ordinary phones over cellular, web browsing, both-ways-at-once calls, and calling 911.

## 2. Hardware

| Device | Radios | Other parts |
|---|---|---|
| Client | 1 x SX1262 | ESP32-S3, microphone, speaker, talk button, emergency button, screen, battery; GPS optional |
| Tower | 1 x SX1262 with a power amplifier, up to 29 dBm (0.8 W) | ESP32-S3, GPS with timing pulse, 6 dBi outdoor antenna, band filter, backup power |

- **Towers must be strong.** In simulation, 22 dBm towers with 3 dBi antennas reached only 12-24% of clients (9.3). Clients stay at 22 dBm, so towers need a sensitive receiver as well as a strong transmitter.
- **More radios are optional, after version 1.** The firmware detects how many a tower has. In simulation a second LoRa radio added less than one call before the first was blocked.
- A dedicated G200 radio is another later option for busy towers, so same-tower calls stop using LoRa time. Client hardware doesn't change.
- **Radios on one mast can deafen each other.** If a tower has more than one, they transmit together or receive together until a test proves the filters and spacing work.
- The exact board models are **not chosen yet**.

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

- **Separate hopping transmitters may not coordinate to avoid each other.** Towers therefore must not plan their hop patterns together.
- There is no extra allowance for directional antennas in this band. With a high-gain antenna, reduce transmit power to stay within 4 W radiated.
- The SX1262 alone transmits up to about 22 dBm (0.16 W), which clients use. Towers add an amplifier.
- **Tower power limit: 29 dBm conducted with a 6 dBi antenna**, or 35 dBm radiated against the 36 dBm limit. Spread over 500 kHz this is about 6.8 dBm per 3 kHz against the limit of 8. A full 30 dBm would leave only 0.2 dB. Measure it, because LoRa's power is not perfectly even.

### 3.2 Modes

| Mode | Modulation | Speed | Voice burst | Estimated sensitivity | Use |
|---|---|---|---|---|---|
| **G200** | GFSK, hopping | 200 kbps | 4.4 ms | about -104 dBm | Same-tower traffic, close clients |
| **L5** | LoRa SF5 / 500 kHz | 62.5 kbps | 10.6 ms | about -113 dBm | Main voice and tower links |
| **L6** | LoRa SF6 / 500 kHz | 37.5 kbps | 18.7 ms | about -116 dBm | Weaker links |
| **L7** | LoRa SF7 / 500 kHz | 21.9 kbps | 30.8 ms | about -118 dBm | Far voice |
| **L8** | LoRa SF8 / 500 kHz | 12.5 kbps | 71.8 ms (slow format) | about -121 dBm | Distant clients, weak tower links |
| **L9** | LoRa SF9 / 500 kHz | 7.0 kbps | 128.3 ms (slow format) | about -123 dBm | Last resort for voice |
| **L10** | LoRa SF10 / 500 kHz | 3.9 kbps | no voice | about -126 dBm | Long-range beacon, emergency text and first contact from distant clients, 20 bytes at most |

Ordinary text, location and control messages use L5 to L9.

GFSK at 50 kbps was considered and dropped: by calculation L5 is faster, hears weaker signals and may use planned channels. M1 will include it once to confirm.

The tower picks each client's mode from measured signal and packet loss, with a margin so it doesn't flip back and forth. The target is 10 dB of spare signal for voice. The schedule tells both ends which mode each slot uses.

A tower is heard further than a client can answer. Clients therefore choose a tower by how well it hears them, not only by how well they hear it.

**Same-tower rule (after version 1; until then every leg uses LoRa)**

- When both people are on the same tower, the tower tries G200 first.
- Each leg is chosen separately. If one person is close and the other far, the close one uses G200 and the far one uses LoRa.
- For a group, close members get one G200 broadcast. If some members are far, the tower adds one LoRa broadcast for them.
- For calls to other towers, a close client still uses G200 to reach its tower. Only the tower links need LoRa.
- If G200 loss gets too high, that leg moves to L5 without ending the call.
- With one radio, G200 frees the shared LoRa channels but still uses the radio's time: 2 ticks per burst instead of 3 for L5. With a dedicated G200 radio, both run at once, provided the antennas are separated well enough.

### 3.3 Channel plan

| Block | Centres | Use |
|---|---|---|
| Link | 8 LoRa channels, 902.4 to 906.6 MHz, 600 kHz apart | Tower to tower |
| G200 (after version 1) | 32 channels, 400 kHz apart: 907.4, 907.8, 908.2, 908.6, 909.4, 909.8, 910.2, then 911.0 to 920.6 MHz | Same-tower traffic. Each tower hops in its own pseudo-random order derived from its ID |
| User | 11 LoRa channels, 921.4 to 927.4 MHz, 600 kHz apart | 1 calling channel, 10 tower home channels |

- A single-radio tower moves between the link and user blocks as its schedule requires. Keeping the blocks apart leaves room to add a second radio later.
- The **calling channel** is where clients look for towers. Each tower serves its clients on its **home channel**. Neighbouring towers pick different ones.
- Each tower also names a **backup channel**, at least 1.2 MHz from its home channel, for retries (4.1).
- The plan leaves 909.000 and 910.525 MHz clear, because existing meshes use them.
- G200 now has fewer than 50 channels, so its limits are 0.25 W conducted and 1 W radiated. Towers must turn their power down for G200: with a 6 dBi antenna, no more than 24 dBm.
- G200's 20 dB bandwidth must be at least 250 kHz and under 400 kHz. Measure it before use. A tower transmitting G200 nonstop uses each channel about 0.31 s in 10 s, against the 0.4 s limit.
- Because hop patterns aren't coordinated, G200 bursts will sometimes collide: about 3% loss with one other active transmitter in range, 15% with five. Error correction and dropping back to L5 handle this.
- LoRa's 6 dB bandwidth must measure at least 500 kHz to count as a digital (wide) channel. Check this in M1.

### 3.4 Timing

- A **frame** is 240 ms, divided into 60 ticks of 4 ms:

| Part | Ticks | Use |
|---|---|---|
| Control | 8 | Two 20-byte L7 messages (14.1 ms, 4 ticks each): one from the tower, one from a client or neighbour. Nearer devices can use L5 or L6 to fit more |
| Traffic | 44 | Voice, text and data |
| Retry | 8 | Second copy of bursts that were missed, on a different channel (4.1) |

- A **superframe** is 64 frames (15.36 s).
- **Long slots:** L10 is too slow for the control part (a 20-byte message takes 92.7 ms). Twice per superframe, the last 24 traffic ticks (96 ms) become a long slot on the calling channel:
  - one sends the tower's L10 beacon
  - 32 frames later, one listens for L10 emergency messages and first contact from distant clients
- Each tower picks its beacon frame out of the 64, avoiding those it hears in use. Towers out of range of each other can reuse a frame.
- **Slow control slots:** L8 and L9 devices can't use the normal control part. A tower that serves any gives up 12 traffic ticks in every fourth frame for one 20-byte L9 message (46.3 ms), taking turns to send and to listen.
- **Hearing other towers:** towers that all send control at the same moment can't hear each other. As a starting point, each tower stays silent in one frame out of four and listens on a neighbour's home channel. M2 must confirm this is enough (question 7).
- In frames with a long slot, a tower keeps voice in the first 20 traffic ticks where it can. On a busy tower, some calls lose one burst.
- The beacon holds network, tower, time, home channel, load, flags and a tag. Longer items, such as passes, are sent in pieces on the home channel.
- Towers align frames using GPS. Without GPS, a tower follows its best-synchronised neighbour.

Standard format, one burst per 240 ms frame:

| Mode | Ticks per voice burst | Bursts per frame | Conversations on one tower (2 bursts each) | Retries per frame |
|---|---|---|---|---|
| G200 | 2 | 22 | 11 | 4 |
| L5 | 3 | 14 | 7 | 2 |
| L6 | 5 | 8 | 4 | 1 |
| L7 | 8 | 5 | 2 | 1 |

Slow format, one burst per two frames (480 ms):

| Mode | Ticks per voice burst | Bursts per two frames | Conversations on one tower (2 bursts each) |
|---|---|---|---|
| L5 | 4 | 22 | 11 |
| L6 | 7 | 12 | 6 |
| L7 | 11 | 8 | 4 |
| L8 | 18 | 4 | 2 |
| L9 | 33 | 2 | 1 |

These are upper limits for one radio. Every tower on a route uses 2 bursts per call, one in and one out, whether it is serving a client or only relaying. L8 and L9 legs use up a tower quickly, so routing avoids them where it can.

### 3.5 Voice burst

There are two formats. **Standard:** Codec2 at 1600 bps gives 48 bytes per 240 ms frame. **Slow:** Codec2 at 1200 bps gives 72 bytes per 480 ms. The slow format sounds rougher and adds delay, but makes L8 and L9 possible.

| Field | Standard | Slow |
|---|---|---|
| Header (type and mode 1, source 2, call 2, counter 3) | 8 | 8 |
| Voice | 48 | 72 |
| End-to-end tag | 8 | 8 |
| Hop tag | 4 | 4 |
| **Total bytes** | **68** | **92** |

- Voice is encrypted from end to end, so towers can't convert between formats. **If any leg needs L8 or L9, the whole call uses the slow format**, set when the talker is given the floor.
- The destination is set when the call starts, so bursts carry only the call number.
- The **end-to-end tag** lets the receiving client check the talker (private and individual calls). It does not cover the mode, which can change at each hop.
- The **hop tag** lets the next radio check the sender before relaying (5.8).
- 68 bytes is the most that fits L7's 8 ticks (30.8 ms of 32 ms), and 92 bytes fits every slow slot. Don't add bytes to either.

LoRa modes use LoRa's own error correction at 4/5. G200 uses rate 2/3, with interleaving. A burst is 240 or 480 ms of speech, too long to hide well, so missed bursts are retried (4.1). Only what is still missing is faded over. M0 tests how this sounds.

## 4. Tower network

- **Finding neighbours:** towers hear each other's beacons, check each other's passes, then measure the link.
- **Routing:** each tower shares its link qualities with the others. All compute the route with the least total airtime, counting expected retries, so a lossy link costs more.
- **Slots:** each link's two towers agree on ticks and channel. Conflicting requests are settled by lowest tower ID, and the loser picks again. A call reserves ticks in order along its route to limit delay.
- **Failure:** a neighbour is considered lost after three missed keepalives. Towers recompute and move active calls.
- **Isolation:** a cut-off tower keeps serving its own clients.
- **User directory:** each tower keeps every client's short number, current tower and last-seen time. The newest signed registration wins.
- **Joining clients** choose the tower with the best signal in both directions (3.2) and roam when another is clearly better for several beacons.

### 4.1 Loss and retries

Loss adds up over a route. A route through 4 towers has 5 radio legs (client, three tower links, client).

1. Each receiver reports missed bursts in its next control message.
2. The sender repeats each missed burst once, in the retry part of the next frame, **on a different channel**: the backup channel for clients, or another agreed link channel at least 1.2 MHz away for towers. A faded channel is often still bad 240 ms later.
   Slow L7, L8 and L9 bursts don't fit the retry part. They are repeated in free traffic ticks when there are any.
3. The listening client buffers one extra burst (240 or 480 ms) to allow for this. That covers a retry on one leg; a burst that needs retries on two or more legs may arrive too late, so real loss will be somewhat higher than the table.
4. The last leg of a group or Public call has many listeners, so it isn't retried.

| Loss per leg | Towers on route | No retries | Individual call | Group or Public |
|---|---|---|---|---|
| 2% | 4 | 10% | 0.2% | 2% |
| 2% | 10 | 20% | 0.4% | 2% |
| 5% | 4 | 23% | 1.2% | 6% |
| 5% | 10 | 43% | 2.7% | 7% |

These assume independent losses and free retry space. Changing channel makes losses more independent but doesn't guarantee it. The retry part holds only two L5 bursts per frame, so M2 must model both.

Spare signal matters as much as retries. By calculation, with 10 dB to spare about 2% of bursts are lost on a mostly clear path, but about 10% on a heavily obstructed one. A link that stays above 5% loss drops to a slower mode or is routed around.

## 5. Identity and registration

### 5.1 Unique identity

- On first start, each device generates its own signing key pair (Ed25519) using the hardware random generator.
- **Permanent ID:** the first 16 bytes of the SHA-256 of its public key. An accidental duplicate is practically impossible.
- **Short number:** assigned at registration and used on air. Admins get separate number ranges so two can't issue the same one while disconnected. Towers reject duplicates.
- Copying a device means extracting its secret key. Turn on the chip's secure boot and flash encryption. If one ID appears at two distant towers at once, both are flagged to admins.

### 5.2 Owner and admins

- Creating a network generates its **owner key**, which defines the network. Every tower holds only the public half.
- The owner key must be kept off the towers, with an offline backup. If it is lost, no new admins can be appointed.
- The owner signs admin passes. Admins sign client and tower passes.

### 5.3 Permission levels

| Level | Public Local | Public Area | Public Network | Manage devices |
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
3. Towers deliver the request to the owner and admins, and hold it if none are online (up to 7 days).
4. Both screens show the same 10-character code, derived from the client's public key. The admin compares it in person or by phone.
5. The admin approves with a level, declines, or blocks.
6. The client receives a signed **pass**: permanent ID, short number, name, level, issue date, expiry date, network ID.

Limits: one open request per device, and at most 5 new requests per tower per hour.

### 5.5 Removal

- The owner or an admin signs a removal, which spreads to all reachable towers. Others receive it when they reconnect.
- Towers then refuse the device. Passes also expire after one year unless renewed.
- Private groups it belonged to get new keys.
- A removed device can still hear Public and can physically transmit. Towers ignore it.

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

A temporary block never stops emergency calls. An admin can grant an operator Network talk range separately.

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

- When a client joins a tower, each checks the other's pass and they agree a **session key** (X25519). Neighbouring towers do the same.
- Every burst sent to a tower carries a hop tag made with that key. The tower drops bursts that fail, then adds a new tag for the next hop.
- For broadcasts to clients, the tower uses a **tower key** given to its registered clients. Any of them could misuse it to forge a broadcast nearby, but towers would not relay the forgery.
- Unregistered clients also agree a session key, tied only to their device ID. It allows access requests and emergency calls, nothing else.
- An L10 emergency message from a registered client carries an 8-byte tag. One from an unregistered client has no tag and is marked "Unregistered".
- The hop tag is only 4 bytes to save airtime. Towers drop a sender after repeated failures.

## 6. Calls

### 6.1 Push-to-talk

1. The user holds the button and the client sends a talk request.
2. The tower checks the pass, level and limits.
3. The call's **referee** grants the floor to one talker, and slots are reserved.
4. The client beeps and the user talks.
5. Releasing the button frees the floor. The route is kept for 5 seconds for quick replies.

Goal: beep within 1 second for a typical route (4 towers). Clients on L8 or L9 may wait about 3 seconds, because their control slots come less often.

**Referee:** for each call, the towers with members choose one of themselves by a fixed calculation, so all reach the same answer. If it fails, the next in order takes over. If the network splits, each half has its own referee; on rejoining, the first in order keeps the role.

### 6.2 Call types

| | Individual | Private group | Public |
|---|---|---|---|
| Route | One path | Only towers with members | By range, below |
| Encryption | Key shared by two devices | Group key | Published key, not private |
| Talk limit | 60 s | 60 s | 30 s, then 5 s pause |
| Not reachable | "Offline" or "busy"; can leave text or short voice message | Call continues without them | - |

- Late joiners hear the current talker from the next control message.
- The talker's name or number is shown.
- Private and individual voice is encrypted from client to client. Towers can see who is calling, but not the content.
- The group creator distributes its key, encrypted to each member.

### 6.3 Public ranges

| Range | Reaches |
|---|---|
| **Local** (default) | Your tower and its direct neighbours |
| **Area** | Towers within 3 hops |
| **Network** | All towers |

Public text goes network-wide for registered users and is rate-limited. Public can be muted but not deleted. **Network** range is the heaviest traffic there is, up to one link burst and one user burst per tower, so only one Network talker is allowed at a time. The screen shows **"Public - not private"**.

### 6.4 Priority

1. Emergency, registered
2. Emergency, unregistered
3. Individual call
4. Private group
5. Public

Users may swap 3 and 4 for what they hear. A higher-priority call can take slots from a lower one.

### 6.5 Text messages

- Registered users can text one person, a private group or Public. Unregistered clients can only send emergency text and access requests.
- Individual and group texts are encrypted from client to client, with the same keys as voice. Public text is not private.
- A message can be up to 160 bytes (about 160 English characters; fewer with accents or emoji), sent in pieces if needed.
- Text uses traffic time that voice isn't using, so it may arrive later when the network is busy. Emergency text goes first.
- Each hop confirms delivery and resends if needed. For individual texts, the sender sees "Delivered" once the other client confirms.
- If the person is offline, their last tower holds the message for up to 7 days.

## 7. Emergency calls

- Hold the emergency button for 3 seconds.
- The call reaches nearby towers, all admins and chosen responders. A responder can extend it to the whole network.
- It carries voice, device ID and location if available. If voice can't get through, the client sends text and location by L10.
- Unregistered calls are marked **"Unregistered"**. Their content, including location, is not private.
- Unregistered limits: 30 s talk, then 5 s pause. After 3 turns, a responder must keep the call open. Limits also apply per tower, because wiping a device gives it a new ID.
- Admins can block repeat abusers.
- **The emergency screen must say: "This does not call 911."** Each network should have at least two responders.

## 8. Security summary

| Threat | Protection | What remains |
|---|---|---|
| Modified client seeks more range | Towers enforce levels | - |
| Cloned device | Secret key, locked storage, duplicate alert | Skilled physical attack |
| Stolen tower | No owner key on it; remove its pass | It can disrupt until removed |
| Recorded transmissions replayed | Counters and session keys | - |
| Fake Public traffic near a listener | Towers check a hop tag before relaying (5.8) | A direct forged broadcast using the published key is possible |
| Jamming | Mode and channel changes | Can't be fully prevented |

Encryption: X25519 key agreement and ChaCha20-Poly1305, using an existing, reviewed library. On-air tags are shortened to 8 bytes end to end and 4 bytes per hop.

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
- **Towers cluster.** Dense areas need many channels, while sparse areas depend on a few long links. An even grid hides both problems.
- **High sites matter.** Counting distance only, 5 km links leave the repeaters in 65 separate groups, 12 km in 19, and 30 km in 2.
- **The layout doesn't prove HopCell's range.** That network's links were made with different radio settings, which HopCell doesn't use. HopCell's voice modes need stronger signals, so each link must be checked against section 3.2.

### 9.2 Design figures

| Item | Figure |
|---|---|
| Towers on a route | 4 typical, 7 busy case, 10 worst case to support |
| Voice delay, 4 towers | about 0.6-0.8 s standard, 1.1-1.5 s slow, including the retry buffer (estimate) |
| Expected calls at once | 5-10. In simulation the first call was blocked after 5-9 were running, before counting retries and control, so the upper end is not assured |
| Link bursts needed by 10 four-tower calls | 30 per frame |
| Link bursts available where all towers hear each other | 112 per frame (8 channels x 14), less where towers are busy or channels clash |
| Boards | 100 for towers, 100 for clients |

These replace the 10 x 10 grid estimates.

### 9.3 Simulated coverage

Simulated on 2026-12-26 using the positions in 9.1 and three terrain assumptions, tuned to roughly match that network's hop counts. Voice needs 10 dB of spare signal.

| Design | Towers joined | Clients reached |
|---|---|---|
| 22 dBm towers, 3 dBi, L5-L7 (version 0.4) | 22-33% | 12-24% |
| 29 dBm towers, 6 dBi, L5-L7 | 63-90% | 55-86% |
| 29 dBm towers, 6 dBi, L5-L9 (this version) | 90-93% | 86-90% |
| Same, best 30 towers only | - | 77-88% |
| Same, best 100 towers only | - | 86-90% |

**Site choice matters more than tower count.** There is no real terrain in this model, and antennas are assumed. Treat it as a comparison between designs, not a coverage promise.

### 9.4 WiFi HaLow hybrid: considered, not in version 1

HaLow (long-range WiFi in the same 902-928 MHz band) was simulated as a second radio for tower links, with LoRa for everything else.

- Its links come out about 10 dB weaker than L5 from a 29 dBm tower. Only about 20% of the usable tower links were strong enough for it.
- It added no coverage, and 0.5-1 extra calls before the first was blocked. That is about the same as a second LoRa radio.
- It shares the band, so it adds the problem of radios deafening each other. Its mesh mode isn't ready on ESP32 boards, so towers would probably need a Linux computer.

It could still suit a few close, busy towers, or moving large data such as firmware updates. Reconsider it after M7 if tower links prove to be the bottleneck.

## 10. Build plan

| Step | Work | Done when |
|---|---|---|
| **M0** | Voice test on a PC: Codec2 1600 with 240 ms gaps and Codec2 1200 with 480 ms gaps, at 0, 2, 5, 10 and 15% loss | Highest acceptable loss is known for each format. If it is under 5%, redesign the burst before going on |
| **M1** | Two-board radio test of every mode, plus GFSK 50 kbps, on a hilltop link, a street-level link and client to tower, using a 29 dBm tower board. Log each burst on two channels | Range and loss logged for each mode and path; power density and LoRa bandwidth measured; benefit of retrying on another channel known; G200 range known |
| **M2** | PC simulator using the real tower and client positions, terrain and M1 results: first a 100-tower area, then all 304 | Beep under 1 s for 95% of calls through 4 towers; loss within the M0 limit through 7; routes recover from a tower failure within 5 s |
| **M3** | Voice between two boards, then through a relay board | Speech understood reliably at each step |
| **M4** | One tower, 3-5 clients, registration, Public | Levels enforced; removal works; bursts with a bad hop tag are dropped |
| **M5** | Three towers with roaming and rerouting | Calls continue after one tower is unplugged |
| **M6** | Text, private groups, individual calls, emergency | All of sections 6 and 7 pass, including L10 emergency text |
| **M7** | Outdoor pilot of version 1, 3-5 towers, at least one on a high site | Two weeks of use with logs reviewed |
| **M8** | After version 1: G200, extra radios, Operators, tower probation and promotion | ISED answer received (question 3); mast separation tested; Operator can't act outside their tower; probation and promotion work |

M0, M1 and the simulator's groundwork can run in parallel. M2's results need M1's measurements. Ask ISED now.

Node positions for M2 come from the mcIRC node database. Keep them out of anything published, since they include people's home locations.

## 11. Open questions

1. **Which boards?** Decides pins, audio and power. Towers need an SX1262 with an amplifier that reaches 29 dBm, ideally one already certified for Canada. None has been checked yet.
2. **Are 8 link and 10 home channels enough where towers cluster?** A typical tower has 13 others within 10 km, and the densest 44. M2 decides. If not, use fewer active towers in dense areas or lower their power.
3. **Regulatory check.** Confirm with ISED or a test lab: whether shared time slots between hopping towers count as prohibited coordination (this affects G200, not version 1), whether using fixed LoRa and hopping GFSK in one device changes the rules, and what certification custom firmware and antennas need. Resolve certification before wide deployment.
4. **Which sites can be high sites?** They decide whether the network joins up and the real number of towers.
5. **Can the ESP32-S3 run Codec2 and the radio together comfortably?** Measure in M3. Codec2 is LGPL 2.1, which adds conditions if firmware is distributed.
6. **Are 64 beacon frames enough where towers cluster?** M2 decides.
7. **Can one radio keep up with control?** It must send its own control messages, hear its neighbours', and report missed bursts in time for the next frame's retry. M2 must model this in detail. If it can't, retries come a frame or two later, or the tower needs a second radio.

## 12. Sources

- Network distribution: mcIRC node database and Public channel log, one radio, read 2026-12-26.
- [ISED RSS-247 Issue 4](https://ised-isde.canada.ca/site/spectrum-management-telecommunications/en/devices-and-equipment/radio-equipment-standards/radio-standards-specifications-rss/rss-247-digital-transmission-systems-dtss-frequency-hopping-systems-fhss-and-licence-exempt-local)
- [Semtech SX1262](https://www.semtech.com/products/wireless-rf/lora-connect/SX1262). GFSK sensitivity is from a third-party copy of the datasheet; LoRa sensitivity is calculated with a 6 dB noise figure.
- [Codec2 source](https://raw.githubusercontent.com/drowe67/codec2/main/src/codec2.c)
- WiFi HaLow: [MM8108-M20 datasheet](https://docs.morsemicro.com/datasheets/mm8108-m20-preliminary-data-sheet), [mesh on ESP32-S3](https://community.morsemicro.com/t/can-i-create-a-mesh-network-using-an-esp32-s3-and-a-fgh100maamd/1734)
