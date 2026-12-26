# HopCell specification

Version 0.6 (draft), 2026-12-26

HopCell is a push-to-talk voice and text network for low-cost 902-928 MHz radio boards. It uses two radios:

- **HaLow** (long-range WiFi, 802.11ah) carries **live voice** between nearby clients and towers.
- **LoRa** carries **text and short voice messages** over long distances.

It needs no internet, cellular service, ordinary WiFi network or central hub.

**Status of the numbers:** airtimes are calculated from modem formulas. Range, capacity and delay are estimates until the radio tests (M1) and simulator (M2) confirm them. Tower and client distribution comes from a working regional mesh (section 9). Only its layout is used, not its radio settings.

## 1. Fixed decisions

1. There are two firmwares: **client** and **tower**. Every tower runs the same image and has the same role.
2. Towers link directly to each other by radio: over HaLow when close enough, otherwise over LoRa.
3. Clients never relay for others.
4. **HopCell carries push-to-talk voice and text messages.** All voice is push-to-talk. There are no phone-style calls: only one person talks at a time.
5. **Live voice uses HaLow only.** This covers Public, private groups, and one-to-one calls inside a cluster.
6. **One-to-one voice beyond HaLow goes over LoRa as a recorded message of up to 10 seconds.** It is not live.
7. **Group and Public voice never goes over LoRa**, except in an emergency. Group and Public text does.
8. LoRa priority is emergency first, then text, then voice messages.
9. Every client has a **Public** group, selected by default.
10. Talking requires registration. Unregistered clients can listen to Public, make emergency calls and request access.
11. The network owner controls registration and permission levels. Registration can be removed.
12. A new tower either joins an existing network with approval or creates its own.
13. Every device has a unique identity.
14. A new tower joins on probation, and its installer can be made an **Operator**, a step below Admin. Promotion is never automatic. This is added after version 1.
15. **Version 1** is 3-5 towers with everything in this document except what is marked "after version 1". The design target stays at 100 towers and 100 clients.

A **cluster** is a set of towers joined by HaLow links. A tower with no HaLow neighbour is a cluster of one.

Not included: connecting ordinary phones over cellular, web browsing, both-ways-at-once calls, live voice between clusters, and calling 911.

## 2. Hardware

| Device | HaLow radio | LoRa radio | Other parts |
|---|---|---|---|
| Client | 1 module, about 23 dBm | 1 x SX1262, 22 dBm | ESP32-S3, microphone, speaker, talk button, emergency button, screen, battery; GPS optional |
| Tower | 1 module, about 27 dBm | 1 x SX1262 with a power amplifier, up to 29 dBm (0.8 W) | Processor (question 2), a 6 dBi outdoor antenna and band filter for each radio, backup power; GPS recommended |

- A client with only a LoRa radio can still send text and voice messages, but can't hear live voice.
- **The two radios share a band and can deafen each other.** They use channels at opposite ends of it (3.2) with a filter on each. Until M1 proves this works, a tower doesn't transmit LoRa while it carries a live call, except in an emergency. Text and voice messages wait.
- A client doesn't use both radios at the same moment.
- **LoRa towers must be strong.** In simulation, cutting towers from 29 to 22 dBm dropped text reach from 66-82% of clients to 36-65%.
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

- HopCell uses only the digital (wide, fixed channel) rules. It does no frequency hopping.
- There is no extra allowance for directional antennas in this band. Radiated power must stay within 4 W (36 dBm).
- **LoRa towers:** 29 dBm with a 6 dBi antenna is 35 dBm radiated. Over 500 kHz this is about 6.8 dBm per 3 kHz against the limit of 8. Measure it, because LoRa's power is not perfectly even. LoRa's 6 dB bandwidth must also measure at least 500 kHz.
- **HaLow towers:** 27 dBm with a 6 dBi antenna is 33 dBm radiated, or about 2 dBm per 3 kHz over 1 MHz.
- **A module's certification may cover only certain antennas.** At least one HaLow module is certified for Canada with a 1 dBi antenna. A 6 dBi antenna may need new testing.

### 3.2 Channel plan

| Block | Channels | Use |
|---|---|---|
| LoRa | 11 channels, 500 kHz wide, 902.4 to 908.4 MHz, 600 kHz apart | 1 calling channel (902.4), 10 tower home channels |
| HaLow | 8 channels, 1 MHz wide, centred at 920.5 to 927.5 MHz | One per cluster |

- All towers in a cluster share one HaLow channel. Neighbouring clusters pick different ones.
- Neighbouring towers pick different LoRa home channels.
- The plan leaves 909.000 and 910.525 MHz clear, because existing meshes use them.
- Check that the chosen HaLow module allows these channels in Canada.
- HaLow starts at 1 MHz wide because that reaches furthest. Each doubling of width costs about 3 dB. Wider channels are an option for towers close together, after version 1.

### 3.3 LoRa modes

A voice message packet is 92 bytes (3.5). A 10-second message is 21 packets.

| Mode | LoRa setting | Speed | One packet | 10 s voice message, per hop | Estimated sensitivity |
|---|---|---|---|---|---|
| **L5** | SF5 / 500 kHz | 62.5 kbps | 13.8 ms | 0.3 s | about -113 dBm |
| **L6** | SF6 / 500 kHz | 37.5 kbps | 23.8 ms | 0.5 s | about -116 dBm |
| **L7** | SF7 / 500 kHz | 21.9 kbps | 39.7 ms | 0.8 s | about -118 dBm |
| **L8** | SF8 / 500 kHz | 12.5 kbps | 71.8 ms | 1.5 s | about -121 dBm |
| **L9** | SF9 / 500 kHz | 7.0 kbps | 128.3 ms | 2.7 s | about -123 dBm |
| **L10** | SF10 / 500 kHz | 3.9 kbps | 236 ms | not allowed | about -126 dBm |

L10 is the **base mode**. Every device listens in L10 when idle, and beacons, requests and emergency text use it. Faster modes are agreed for each transfer.

### 3.4 Sharing the LoRa channel

LoRa needs no time slots, so towers don't need GPS timing.

1. An idle tower listens on its home channel in L10. Its clients listen there too.
2. To send, a device checks that the receiver's home channel is quiet, then sends a short L10 request: who, how much, what priority.
3. The receiver answers with the fastest mode the signal allows, with 10 dB to spare where possible, or "wait".
4. The sender sends its packets in that mode, for **at most 1 second**, then stops and listens. Longer transfers continue in further turns, so emergencies and text can get in between.
5. The receiver lists the missing packets, and only those are sent again.
6. With no answer, the sender waits a random time that grows with each try, and tries again. After 5 failed tries it picks another route.

Each tower sends an L10 beacon on the calling channel about every 30 seconds, at a slightly random time. It holds network, tower, home channel, HaLow channel, load, flags and a tag. New clients listen for beacons on the calling channel. Towers also listen there when they start up and briefly at random times, to find new neighbours.

### 3.5 Voice formats

| | Live (HaLow) | Voice message (LoRa) |
|---|---|---|
| Codec | Codec2, 1600 bps | Codec2, 1200 bps |
| Packet covers | 240 ms | 480 ms |
| Header | 8 bytes | 8 bytes |
| Voice | 48 bytes | 72 bytes |
| End-to-end tag | 8 bytes | 8 bytes |
| Hop tag | 4 bytes | 4 bytes |
| **Total** | **68 bytes** | **92 bytes** |

- The header is type 1, source 2, call or message number 2, counter 3. The destination is given when the call or transfer starts.
- The **end-to-end tag** lets the receiving client check the talker (private and one-to-one voice). The **hop tag** lets the next radio check the sender before relaying (5.8).
- HaLow resends lost packets itself. What is still missing in live voice is faded over.
- Clearer live voice at about 16 kbps is possible after version 1, but cuts the number of calls to about a third (9.3).

## 4. Tower network

### 4.1 Clusters over HaLow

- Towers in HaLow range of each other link up and form a cluster. A link needs 10 dB of spare signal.
- Live voice should cross **3 tower links or fewer. 5 is the limit.** Beyond that, one-to-one voice becomes a voice message.
- Each tower measures how busy the HaLow channel is. New live calls are refused with "busy" once voice would use more than half of the channel's time. Emergency calls are never refused; the lowest-priority call is dropped instead.
- Clusters are never joined into one large live network. If two clusters come into HaLow range, they move to one channel when no call is active.

### 4.2 Long distance over LoRa

- LoRa joins the clusters and single towers into one network for text and voice messages.
- Each message is passed from tower to tower and stored until the next tower confirms it.
- **Mixed routes:** a message uses HaLow links wherever they exist and LoRa only for the gaps. This saves LoRa airtime.

### 4.3 Routing and upkeep

- **Finding neighbours:** towers hear each other's beacons, check each other's passes, then measure the link on both radios.
- **Routing:** each tower shares its link qualities with the others. All compute the route with the least total airtime, counting expected resends. Updates are sent only when something changes noticeably, to save airtime.
- **Failure:** a neighbour is lost after three missed keepalives on HaLow or three missed beacons on LoRa. Towers recompute; messages continue from the last tower holding them.
- **Isolation:** a cut-off tower keeps serving its own clients.
- **User directory:** each tower keeps every client's short number, current tower and last-seen time. The newest signed registration wins.
- **Joining clients** choose the tower with the best signal in both directions, preferring one within HaLow range. They roam when another is clearly better for several checks.
- **Time:** devices need the correct date to check passes. Towers get it from GPS or a neighbour; clients get it from their tower.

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

- When a client joins a tower, each checks the other's pass and they agree a **session key** (X25519). Neighbouring towers do the same. One key set covers both radios.
- Every packet sent to a tower carries a hop tag made with that key. The tower drops packets that fail, then adds a new tag for the next hop.
- **HaLow's own WiFi password is not relied on.** Any HopCell device may connect to a tower's HaLow, and HopCell's passes decide what it can do.
- For broadcasts to clients, the tower uses a **tower key** given to its registered clients. Any of them could misuse it to forge a broadcast nearby, but towers would not relay the forgery.
- Unregistered clients also agree a session key, tied only to their device ID. It allows access requests and emergency calls, nothing else.
- An L10 emergency message from a registered client carries an 8-byte tag. One from an unregistered client has no tag and is marked "Unregistered".
- The hop tag is only 4 bytes to save airtime. Towers drop a sender after repeated failures.

## 6. Voice and text

### 6.1 Which path voice takes

| Who you are talking to | Path | Screen shows |
|---|---|---|
| One person, reachable over HaLow within 5 tower links | Live, HaLow | **Live** |
| One person, anywhere else on the network | Voice message, LoRa | **Long range, 10 s** |
| Private group | Live, HaLow. Reaches members in your cluster | **Live**, with how many members can hear |
| Public | Live, HaLow. Reaches the chosen range in your cluster (6.5) | **Live, Public - not private** |

The client picks the path before the talk beep, so the user knows which rules apply. If someone moves out of HaLow range during a call, the next press of the button uses long range.

### 6.2 Live push-to-talk

1. The user holds the button and the client sends a talk request.
2. The tower checks the pass, level, limits and how busy the channel is.
3. The call's **referee** grants the floor to one talker.
4. The client beeps and the user talks.
5. Releasing the button frees the floor.

Goal: beep within 0.5 seconds inside a cluster.

**Referee:** for each live call, the towers with members choose one of themselves by a fixed calculation, so all reach the same answer. If it fails, the next in order takes over. If a cluster splits, each part has its own referee; on rejoining, the first in order keeps the role. A group with members in several clusters has a separate live conversation in each.

| | One-to-one | Private group | Public |
|---|---|---|---|
| Encryption | Key shared by two devices | Group key | Published key, not private |
| Talk limit | 60 s | 60 s | 30 s, then 5 s pause |
| Not reachable | Switches to long range | Continues without them | - |

- Late joiners hear the current talker within a second or so.
- The talker's name or number is shown.
- Private and one-to-one voice is encrypted from client to client. Towers can see who is calling, but not the content.
- The group creator distributes its key, encrypted to each member.

### 6.3 Long-range voice messages

1. The user holds the button and talks for **up to 10 seconds**. The client beeps at 8 seconds and stops at 10.
2. On release, the client sends the recording to its tower, over HaLow if in range, otherwise over LoRa.
3. Towers pass it along (4.2). Missing pieces are resent, so it arrives complete.
4. The other client plays it once enough has arrived to play without gaps, and confirms. The sender sees "Delivered".

**Limits**

- **One message at a time per person.** The next can be sent once the last is delivered or has failed, and at least 10 seconds after it was sent.
- Voice messages may use at most **30% of a LoRa channel's time**, measured over 5 minutes. Above that, the client shows "Long range busy" and offers to send text.
- A message not delivered within 2 minutes to someone who is online is marked "Failed".
- If the person is offline, their last tower holds up to 3 voice messages for 7 days.

Expected delivery is about 4-8 seconds after release on a typical 4-tower route using LoRa throughout, and less when part of the route is HaLow. It takes longer when the channel is busy.

### 6.4 Text messages

- Registered users can text one person, a private group or Public. Unregistered clients can only send emergency text and access requests.
- **Text reaches the whole network**, over HaLow inside a cluster and LoRa between clusters. This keeps group members in other clusters included when they can't hear the group's voice.
- One-to-one and group texts are encrypted from client to client, with the same keys as voice. Public text is not private, and is rate-limited.
- A message can be up to 160 bytes (about 160 English characters; fewer with accents or emoji). That is 3 LoRa packets at most.
- Each hop confirms delivery and resends if needed. For one-to-one texts, the sender sees "Delivered" once the other client confirms.
- If the person is offline, their last tower holds the message for up to 7 days.

### 6.5 Public voice ranges

| Range | Reaches |
|---|---|
| **Local** (default) | Your tower and its direct HaLow neighbours |
| **Area** | Towers within 3 HaLow links |
| **Cluster** | Every tower in your cluster |

Every tower in range must repeat Public voice on the same channel, so wide ranges are expensive. Only one Cluster talker is allowed at a time. Public can be muted but not deleted.

### 6.6 Priority

| Order | Live voice (HaLow) | LoRa |
|---|---|---|
| 1 | Emergency, registered | Emergency, registered |
| 2 | Emergency, unregistered | Emergency, unregistered |
| 3 | One-to-one | Network control |
| 4 | Private group | Text |
| 5 | Public | Voice messages |

Users may swap one-to-one and private group for what they hear. On HaLow, a higher-priority call can end a lower one. On LoRa, higher priority goes first at the next turn, within about a second.

## 7. Emergency calls

- Hold the emergency button for 3 seconds.
- The client first sends an **emergency text with device ID, and location if available**, on both radios. This is the part most likely to get through.
- **Inside the cluster**, voice is live and reaches nearby towers, admins and chosen responders. A responder can extend it to the whole cluster.
- **Beyond the cluster**, emergency voice goes over LoRa as 10-second messages to all admins and chosen responders. This is the one case where LoRa voice goes to several people. The 30% limit and the pause between messages don't apply to registered users.
- Unregistered calls are marked **"Unregistered"**. Their content, including location, is not private.
- Unregistered limits: 30 s live talk, then 5 s pause, or one 10-second message every 30 seconds. After 3 turns, a responder must keep the call open. Limits also apply per tower, because wiping a device gives it a new ID.
- Admins can block repeat abusers.
- **The emergency screen must say: "This does not call 911."** Each network should have at least two responders.

## 8. Security summary

| Threat | Protection | What remains |
|---|---|---|
| Modified client seeks more range | Towers enforce levels | - |
| Cloned device | Secret key, locked storage, duplicate alert | Skilled physical attack |
| Stolen tower | No owner key on it; remove its pass | It can disrupt until removed. Stored messages stay encrypted, except Public |
| Recorded transmissions replayed | Counters and session keys | - |
| Fake Public traffic near a listener | Towers check a hop tag before relaying (5.8) | A direct forged broadcast using the published key is possible |
| Flooding LoRa with voice messages | One at a time per person, 30% limit, text goes first | Many devices together can still slow it |
| Jamming | Two radios at different ends of the band | Can't be fully prevented |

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
- **Towers cluster.** This suits HaLow inside the clusters and LoRa between them.
- **High sites matter for LoRa.** Counting distance only, 5 km links leave the repeaters in 65 separate groups, 12 km in 19, and 30 km in 2.
- **The layout doesn't prove HopCell's range.** That network's links were made with different radio settings, which HopCell doesn't use.

### 9.2 Simulated reach

Simulated on 2026-12-26 using those positions and three terrain assumptions, tuned to roughly match that network's hop counts. Links need 10 dB of spare signal.

| | 100 towers | All 304 towers |
|---|---|---|
| Clients with live voice (HaLow) | 67-80% | 67-80% |
| Two random clients who can talk live | 2-6% | 3-8% |
| Clients a typical user can reach live | 3-5 | 3-9 |
| Clusters of 2 or more towers | 6-9 | 24-32 |
| Towers on their own | 15-18 | 54-94 |
| Clients reached by text (L10) | 66-82% | 89-92% |

- The 100 towers were chosen for HaLow reach. Chosen for LoRa instead, 100 towers reached 86-90% of clients with L9 or better, which is enough for voice messages. **Real sites must balance both.**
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
| Voice messages per minute on one shared LoRa channel, 4-tower route | about 4 with L7, 2-3 with L8, at 30% use |
| Boards | 100 for towers, 100 for clients, each with a HaLow module and a LoRa radio |

## 10. Build plan

| Step | Work | Done when |
|---|---|---|
| **M0** | Voice test on a PC: Codec2 1600 with 240 ms gaps at 0, 2, 5 and 10% loss, and a clean 10-second Codec2 1200 message | Both are understandable; highest acceptable live loss is known |
| **M1a** | **HaLow test, the riskiest part.** Client to tower, tower to tower, and both at once on one module | It is known whether one module can do both, on which processor, and with what range and delay |
| **M1b** | LoRa test of every mode with a 29 dBm tower board, on a hilltop link, a street-level link and client to tower | Range and loss logged; power density and bandwidth measured |
| **M1c** | Both radios on one mast, with filters | Loss on each radio while the other transmits is known; the rule in section 2 is kept or dropped |
| **M2** | PC simulator using the real positions, terrain and M1 results: first a 100-tower area, then all 304 | Live loss within the M0 limit over 3 links; 95% of voice messages on 4-tower routes delivered within 15 s at 30% use; text not delayed by voice messages beyond 2 s per hop |
| **M3** | Live voice between two clients through one tower | Beep within 0.5 s; speech understood reliably |
| **M4** | One tower, 3-5 clients, registration, Public | Levels enforced; removal works; packets with a bad hop tag are dropped |
| **M5** | Three towers linked by HaLow, with roaming | Live calls recover within 5 s after one tower is unplugged |
| **M6** | Two clusters joined only by LoRa: text and voice messages | All four LoRa rules hold: 10-second limit, one at a time, priority order, and group text without group voice |
| **M7** | Private groups and emergency | All of sections 6 and 7 pass |
| **M8** | Outdoor pilot of version 1, 3-5 towers, at least one on a high site | Two weeks of use with logs reviewed |
| **M9** | After version 1: Operators, tower probation and promotion, clearer live voice, wider HaLow channels | Operator can't act outside their tower; probation and promotion work |

M0 and M1 can run in parallel. **Don't order parts for more than a test set until M1a and M1c pass.**

**If M1a fails:** use a second HaLow module on linked towers, or a small Linux computer. If neither works, each tower becomes its own cluster: live voice stays on one tower, and LoRa carries everything else.

Node positions for M2 come from the mcIRC node database. Keep them out of anything published, since they include people's home locations.

## 11. Open questions

1. **Can one HaLow module serve clients and link to other towers at once?** Not confirmed. Morse Micro's 802.11s mesh is still beta on Linux, and its relay feature for small boards is alpha. M1a decides.
2. **Which processor for towers?** An ESP32-S3 is cheapest, and Morse Micro's ESP32 software includes access-point and client examples, but it is a pre-release. A small Linux computer has better HaLow support but costs more and uses more power.
3. **Which boards and modules?** Towers need an SX1262 with an amplifier that reaches 29 dBm. HaLow modules should be certified for Canada; some are listed as such, but the ones in the ESP32 guides read so far don't mention it.
4. **Certification.** What do custom firmware, higher-gain antennas and two transmitters in one box need in Canada? Ask ISED or a test lab now, and resolve it before wide deployment.
5. **Will filters separate the two radios?** If not, LoRa waits whenever a tower carries a live call, which could delay messages on busy towers.
6. **Are 10 LoRa home channels enough where towers cluster?** A typical tower has 13 others within 10 km, and the densest 44. M2 decides.
7. **How long will a client's battery last?** It must listen on both radios. Measure in M3.
8. **Can the ESP32-S3 run Codec2 and both radios together comfortably?** Measure in M3. Codec2 is LGPL 2.1, which adds conditions if firmware is distributed.
9. **Which sites can be high sites?** They decide whether LoRa joins the clusters together.

## 12. Sources

- Network distribution: mcIRC node database and Public channel log, one radio, read 2026-12-26.
- [ISED RSS-247 Issue 4](https://ised-isde.canada.ca/site/spectrum-management-telecommunications/en/devices-and-equipment/radio-equipment-standards/radio-standards-specifications-rss/rss-247-digital-transmission-systems-dtss-frequency-hopping-systems-fhss-and-licence-exempt-local)
- [Semtech SX1262](https://www.semtech.com/products/wireless-rf/lora-connect/SX1262). LoRa sensitivity is calculated with a 6 dB noise figure.
- [Codec2 source](https://raw.githubusercontent.com/drowe67/codec2/main/src/codec2.c)
- WiFi HaLow: [MM8108-M20 datasheet](https://docs.morsemicro.com/datasheets/mm8108-m20-preliminary-data-sheet), [mesh on ESP32-S3](https://community.morsemicro.com/t/can-i-create-a-mesh-network-using-an-esp32-s3-and-a-fgh100maamd/1734)
- HaLow software and modules: [Morse Micro for ESP32](https://components.espressif.com/components/morsemicro/halow), [OpenWrt release notes](https://docs.morsemicro.com/software-releases/openwrt-software-release-notes), [module list](https://morsemicro.com/products/modules)
