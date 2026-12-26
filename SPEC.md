# HopCell specification

Version 0.3 (draft), 2026-12-26

HopCell is a push-to-talk voice and text network for low-cost 902-928 MHz radio boards. Clients connect to towers, and towers relay to each other directly by radio. It needs no internet, WiFi link or central hub.

**Status of the numbers:** airtimes are calculated from modem formulas. Range, capacity and delay are estimates until the radio test (M1) and simulator (M2) confirm them.

## 1. Fixed decisions

1. There are two firmwares: **client** and **tower**. Every tower runs the same image and has the same role.
2. Towers link directly to each other by radio.
3. Clients never relay for others.
4. All voice is push-to-talk, for both individual and group calls.
5. Every client has a **Public** group, selected by default.
6. Talking requires registration. Unregistered clients can listen to Public, make emergency calls and request access.
7. The network owner controls registration and permission levels. Registration can be removed.
8. A new tower either joins an existing network with approval or creates its own.
9. Every device has a unique identity.
10. HopCell uses both LoRa and GFSK. Traffic that stays on one tower uses fast GFSK (G200) whenever the signal allows, leaving the LoRa channels for distant clients and tower links.
11. A new tower joins on probation, and its installer can be made an **Operator**, a step below Admin. Promotion is never automatic.

Not included: connecting ordinary phones over cellular, web browsing, both-ways-at-once calls, and calling 911.

## 2. Hardware

| Device | Radios | Other parts |
|---|---|---|
| Client | 1 x SX1262 | ESP32-S3, microphone, speaker, talk button, emergency button, screen, battery; GPS optional |
| Tower | 2 x SX1262 (user radio + link radio) | ESP32-S3 per radio or one driving both, GPS with timing pulse, outdoor antennas, backup power |

- The tower firmware detects how many radios it has. One radio works at reduced capacity; extra link radios add capacity.
- **Optional third radio, for busy towers:** a dedicated G200 radio, so same-tower calls also stop using the LoRa user radio's time. Client hardware doesn't change.
- Radios on one mast need antenna separation, and possibly filters, so they don't deafen each other.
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
- The SX1262 transmits up to about 22 dBm (0.16 W).

### 3.2 Modes

| Mode | Modulation | Speed | Voice burst | Estimated sensitivity | Use |
|---|---|---|---|---|---|
| **G200** | GFSK, hopping | 200 kbps | 4.3 ms | about -104 dBm | Same-tower traffic, close clients |
| **L5** | LoRa SF5 / 500 kHz | 62.5 kbps | 10.6 ms | about -113 dBm | Main voice and tower links |
| **L6** | LoRa SF6 / 500 kHz | 37.5 kbps | 18.1 ms | about -116 dBm | Weaker links |
| **L7** | LoRa SF7 / 500 kHz | 21.9 kbps | 30.8 ms | about -118 dBm | Far voice |
| **L10** | LoRa SF10 / 500 kHz | 3.9 kbps | no voice | about -126 dBm | Beacons, text, location, emergency text |

GFSK at 50 kbps was considered and dropped: by calculation L5 is faster, hears weaker signals and may use planned channels. M1 will include it once to confirm.

The tower picks each client's mode from measured signal and packet loss, with a margin so it doesn't flip back and forth. The schedule tells both ends which mode each slot uses.

**Same-tower rule**

- When both people are on the same tower, the tower tries G200 first.
- Each leg is chosen separately. If one person is close and the other far, the close one uses G200 and the far one uses LoRa.
- For a group, close members get one G200 broadcast. If some members are far, the tower adds one LoRa broadcast for them.
- For calls to other towers, a close client still uses G200 to reach its tower. Only the tower links need LoRa.
- If G200 loss gets too high, that leg moves to L5 without ending the call.
- With one user radio, G200 frees the shared LoRa channels but still uses the radio's time: 2 ticks per burst instead of 3 for L5. With the optional third radio, both run at once, provided the antennas are separated well enough.

### 3.3 Channel plan

| Block | Centres | Use |
|---|---|---|
| LoRa | 8 channels, 902.4 to 906.6 MHz, 600 kHz apart | Beacons, user voice, tower links. Neighbouring towers pick different channels |
| GFSK | 51 channels, 907.4 to 927.4 MHz, 400 kHz apart | G200 only. Each tower hops in its own pseudo-random order derived from its ID |

- One LoRa channel is the **calling channel**, where clients look for towers.
- Because hop patterns aren't coordinated, G200 bursts will sometimes collide: about 2% loss with one other active transmitter in range, 9% with five. Error correction and dropping back to L5 handle this.
- G200 deviation must keep the 20 dB bandwidth under 400 kHz. Measure it before use.
- Eight LoRa channels may be too few for 100 towers. See open question 2.

### 3.4 Timing

- A **frame** is 240 ms, divided into 60 ticks of 4 ms.
- 8 ticks carry control (join, talk requests, scheduling). 52 carry traffic.
- A **superframe** is 64 frames (15.36 s). Tower beacons take turns within it.
- Towers align frames using GPS. Without GPS, a tower follows its best-synchronised neighbour.

| Mode | Ticks per voice burst | Bursts per frame | Conversations on one tower (2 bursts each) |
|---|---|---|---|
| G200 | 2 | 26 | 13 |
| L5 | 3 | 17 | 8 |
| L6 | 5 | 10 | 5 |
| L7 | 8 | 6 | 3 |

With the third radio, a tower could carry up to 13 G200 and 8 L5 conversations at once (estimate).

### 3.5 Voice burst

Codec2 at 1600 bps gives 64 bits per 40 ms, so one 240 ms frame carries six codec frames, or 48 bytes.

| Field | Bytes |
|---|---|
| Header (network, type, source, destination, call, counter, mode) | 10 |
| Voice | 48 |
| Authentication tag | 8 |
| **Total** | **66** |

LoRa modes use LoRa's own error correction at 4/5. G200 uses rate 2/3, with interleaving. A lost burst is hidden by fading the last sound.

## 4. Tower network

- **Finding neighbours:** towers hear each other's beacons, check each other's passes, then measure the link.
- **Routing:** each tower shares its link qualities with the others. All compute the route with the least total airtime.
- **Slots:** each link's two towers agree on ticks and channel. Conflicting requests are settled by lowest tower ID, and the loser picks again. A call reserves ticks in order along its route to limit delay.
- **Failure:** a neighbour is considered lost after three missed keepalives. Towers recompute and move active calls.
- **Isolation:** a cut-off tower keeps serving its own clients.
- **User directory:** each tower keeps every client's short number, current tower and last-seen time. The newest signed registration wins.
- **Joining clients** choose the strongest tower and roam when another is clearly better for several beacons.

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

- **Join:** same request process, approved by the owner or an admin. The tower starts on probation (5.7).
- **Create:** the installer becomes owner of a new, separate network.
- Removing a tower works like removing a client.

### 5.7 Operators and tower probation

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

## 6. Calls

### 6.1 Push-to-talk

1. The user holds the button and the client sends a talk request.
2. The tower checks the pass, level and limits.
3. The call's **referee** grants the floor to one talker, and slots are reserved.
4. The client beeps and the user talks.
5. Releasing the button frees the floor. The route is kept for 5 seconds for quick replies.

Goal: beep within 1 second for a typical route.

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

Public text goes network-wide for registered users and is rate-limited. Public can be muted but not deleted. The screen shows **"Public - not private"**.

### 6.4 Priority

1. Emergency, registered
2. Emergency, unregistered
3. Individual call
4. Private group
5. Public

Users may swap 3 and 4 for what they hear. A higher-priority call can take slots from a lower one.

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
| Fake Public traffic near a listener | Towers authenticate what they relay | A direct forged broadcast using the published key is possible |
| Jamming | Mode and channel changes | Can't be fully prevented |

Encryption: X25519 key agreement and ChaCha20-Poly1305, using an existing, reviewed library. The on-air tag is shortened to 8 bytes.

## 9. Planning target: 100 towers, 100 clients

For a 10 x 10 grid: average route 6.6 hops, longest 18.

| Item | Estimate |
|---|---|
| Expected calls at once | 5-10 |
| Random individual calls at once, L5 links | about 50, if enough LoRa channels are available |
| Typical voice delay | about 1 s |
| Boards | 200 for towers, 100 for clients |

These replace earlier estimates, which assumed 50 kbps GFSK and coordinated hopping.

## 10. Build plan

| Step | Work | Done when |
|---|---|---|
| **M1** | Two-board radio test of every mode, plus GFSK 50 kbps | Range and loss logged for each mode; G200 range and switching point known |
| **M2** | PC simulator with 100 towers | Beep under 1 s for 95% of typical calls; routes recover from a tower failure within 5 s |
| **M3** | Voice between two boards, then through a relay board | Speech understood reliably at each step |
| **M4** | One tower, 3-5 clients, registration, Public | Levels enforced; removal works; Operator can't act outside their tower |
| **M5** | Three towers with roaming and rerouting | Calls continue after one tower is unplugged; probation and promotion work |
| **M6** | Private groups, individual calls, emergency | All of sections 6 and 7 pass |
| **M7** | Outdoor pilot | Two weeks of use with logs reviewed |

M1 and M2 can run in parallel.

## 11. Open questions

1. **Which boards?** Decides pins, audio and power.
2. **Are eight LoRa channels enough for 100 towers?** M2 decides. If not, narrow the G200 block: 25-49 hopping channels of at least 250 kHz are allowed, but at a lower power limit (0.25 W conducted, 1 W radiated).
3. **Regulatory check.** Confirm with ISED or a test lab: whether shared time slots between hopping towers count as prohibited coordination, and what certification custom firmware and antennas need. Resolve this before wide deployment.
4. **Coverage area and terrain?** Decides the real number of towers.
5. **Can the ESP32-S3 run Codec2 and the radio together comfortably?** Measure in M3. Codec2 is LGPL 2.1, which adds conditions if firmware is distributed.

## 12. Sources

- [ISED RSS-247 Issue 4](https://ised-isde.canada.ca/site/spectrum-management-telecommunications/en/devices-and-equipment/radio-equipment-standards/radio-standards-specifications-rss/rss-247-digital-transmission-systems-dtss-frequency-hopping-systems-fhss-and-licence-exempt-local)
- [Semtech SX1262](https://www.semtech.com/products/wireless-rf/lora-connect/SX1262). GFSK sensitivity is from a third-party copy of the datasheet; LoRa sensitivity is calculated with a 6 dB noise figure.
- [Codec2 source](https://raw.githubusercontent.com/drowe67/codec2/main/src/codec2.c)
