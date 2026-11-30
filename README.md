# iZeroth: Yell

**Yell** turns Azeroth's world chatter — Trade, General, Guild, nearby Yells/Says, Emotes, Boss yells, and Achievements — into a clean, scrollable microblog feed inside the **[iZeroth](https://github.com/Topping/iZeroth)** phone.

## Features

* **Live Filtered Streams:** Switch between **For you**, **Channels**, **Guild**, and **Nearby** feeds, or swipe horizontally to change tabs.
* **Automatic Spam Folding:** Repeated Trade/LFG lines collapse into a compact `×N` counter instead of flooding your screen.
* **Quick Whisper Reply & Notifications:** One-tap `/w` reply button, class-colored handles, unread icon badges, and configurable settings inside iZeroth's **Settings** app.
* **Yell to the Mesh (v0.2, optional [AzNet](https://github.com/Topping/AzNet)):** Write a short yell (200 characters, `#tags` welcome) and it reaches other Yell users over the AzNet peer-to-peer mesh. Their yells from the last 24 hours show in your feed and under the **Mesh** filter, and the heart becomes a vote. One yell a minute, at most 18 per 14 days. Only what you type in the composer is published: chat that Yell collects is never sent anywhere. Turn it off under **Settings → Yell: post & read on the AzNet mesh**, or pause AzNet with `/aznet off`.
  * **Mesh-wide limit:** players who only know you through gossip also accept at most 60 posts and replies from you across *all* AzNet apps per 14 days. Yell counts your posts in the apps it knows (Yell and Scrolls), warns from 50 and refuses at 60. The AzNet SDK cannot count your replies or posts in other apps, so the real total can be higher than what Yell shows; leave yourself some room if you also reply a lot in Scrolls.
  * **Whispers:** the reply button uses the game's own whisper (`ChatFrameUtil.SendTell`), so two-part "First Last" names work. On a client without it, the button is hidden for two-part names, because `/w First Last` would whisper "First".

## Requirements

* **[iZeroth](https://github.com/Topping/iZeroth)** (smartphone shell & UI kit)
* Optional: **[AzNet](https://github.com/Topping/AzNet)** for mesh yells. Without it, Yell is the chat-only feed.

Open in-game with `/phone` (or `/phone yell`).

## Development

Tests run in Node against sibling checkouts of `../AzNet` (with its `node_modules`) and `../iZeroth`: `npm test`.

## License

Released under the [MIT License](LICENSE).
