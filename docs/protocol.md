# The protocol: `ringpane/1`

This is what the app and the Mac agree on, for whoever wants to build another client or check the security.

## Requests

The service listens on `127.0.0.1:10990`. `tailscale serve` puts https in front of it, reachable from your own Tailscale network only. The app only accepts an https address, except for a Mac on `127.0.0.1` or `localhost`, which the simulator uses.

| Request | Body | Answer |
|---|---|---|
| `GET /agents` | none | `agents`, `call`, `ringing`, `on_line`, `measured` |
| `POST /call` | `{"agent": "<id>"}` | `{"result": "ok", "line": {"ip", "port", "key"}}`, with the key in base64, or `{"result": "refused", "reason"}` |
| `POST /line` | `{}` | the line of the running call, for when the app restarted |
| `POST /hangup` | `{}` | `{"result": "ok"}`, or `partial` with a `reason` when it is not certain that everything closed |
| `POST /pair` | `{"name": "<name of the iPhone>"}` | `{"device": "<id>"}` |

Every answer carries `"contract": "ringpane/1"`. An error is `{"error": "<text>"}` with a status of 400 or higher. Status 504 on `/call` means that the line may still be open, so the app hangs up first.

An agent has an `id`, a `name`, a `state` (`waiting`, `busy`, `idle`, `asleep` or `unknown`) and `since`. `call` is who is on the line and `ringing` who has not picked up yet, also when an agent does the transfer.

## Signatures

Every request has four headers:

```
X-Device     the id from /pair, or "pair" while pairing
X-Time       seconds since 1970
X-Nonce      32 random hexadecimal digits
X-Signature  HMAC-SHA256(key, "ringpane/1\n<METHOD>\n<path>\n<time>\n<nonce>\n<sha256 of the body>")
```

The Mac refuses a request that is more than a minute old or new, and a nonce it has seen before, also after a restart. An answer is signed over `ringpane/1`, `answer`, the nonce of the request, the status and the SHA-256 of the body. The app believes nothing without that signature. A request that is not signed well gets a 401 without a signature, and does not hear what was wrong.

## Pairing

`ringpane pair` shows a code of 16 characters out of 30 letters and digits that do not look alike. That is 78 bits. The key of the iPhone is `HMAC-SHA256(code, "ringpane/1\npair")`, with the code in capitals and without dashes, and both sides calculate it. So the code and the key never cross the network, and an answer that is not signed with that key does not come from your Mac. A code works once and lasts five minutes. Clear the terminal after pairing: whoever reads the code later knows the key. Pairing again replaces the previous iPhone and ends its call.

On the iPhone the key is in the keychain, on that device only. On the Mac it is in `~/.config/ringpane/device.json`, which only your account can read. If others can read that file, the service refuses to work.

## Sound

UDP to the Tailscale address of the Mac, port 10991. Every line gets a new key of 32 bytes, which the app receives in the signed answer to `/call`.

```
byte 0       1 = from the iPhone, 2 = from the Mac
bytes 1-5    a random number, new every time a side starts
bytes 6-11   counts from 1
then         ChaCha20-Poly1305. The first 12 bytes are the nonce, "RL1" and those bytes are the extra data
```

Inside is `0` (still there), `1` with 480 samples of 16 bits, or `2` (hung up). A side sends something at least once a second. Silence is not sent. The Mac answers to the address the last genuine packet came from. That is meant to let a call survive the move from wifi to 5G.

A packet that was changed, repeated, sent back to its sender or made with another key is dropped without an answer.

## What this protects against, and what not

It protects against another device in your Tailscale network, a program that pretends to be the Mac, and somebody who records or repeats traffic.

It does not protect against somebody with access to your account on the Mac, because they can type into your sessions anyway. And not against somebody who holds your unlocked iPhone. Lost it? Run `ringpane unpair`. That also ends a running call.

The agent can do on the phone whatever it can do on screen. Ringpane tells it that a spoken yes is not enough to delete, spend, publish or change servers. That is an instruction and not a lock. The lock is in the permission settings of Claude Code.
