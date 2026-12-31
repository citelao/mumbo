# Latency meter

Measures how late a phone's voice is heard on this computer, through real
microphones, speakers and servers.

It plays a few phrases that the phone picks up, and records both those and the
copies that mumbo plays back moments later. Both are in one recording, so no
clocks need to match.

## Setup

1. Join the same server with mumbo on this computer and on the phone. Mute this
   computer, and unmute the phone.
2. Have the computer's sound reach the phone: use speakers, or hold headphones
   against the phone's microphone.
3. Pick an input that hears what the computer plays. An audio interface's
   loopback channel is best, as it can't pick up the room. A microphone near the
   speakers works too.

## Usage

This plays sound out loud on the default output.

```bash
cargo run -p latency-meter -- --list
cargo run -p latency-meter -- "Scarlett 2i2 4th Gen" 3
```

The second argument is the channel, counting from 1.

## Reading the results

- The time includes everything: the phone's microphone and voice processing,
  the network both ways, and mumbo's playback here.
- "not heard" means the copy never arrived within 2.5 s, or was too distorted
  to recognize. The phone's noise removal may do that.
- The phone hears the copies too, and sends them again. Only the first one
  counts.
