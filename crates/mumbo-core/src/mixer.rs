use std::{
    collections::HashMap,
    io::Error,
    time::{Duration, Instant},
};

use tokio::sync::watch;

const OUTPUT_SAMPLE_RATE: u32 = 48_000;

/// 10 ms at 48 kHz: the frame size `NetEq::get_audio` produces.
pub const MIX_FRAME_SAMPLES: usize = OUTPUT_SAMPLE_RATE as usize / 100;

/// NetEq routes packets to decoders by RTP payload type; we only have Opus.
const OPUS_PAYLOAD_TYPE: u8 = 0;

/// Adapts libopus to NetEq's decoder interface.
struct OpusDecoder(opus::Decoder);

impl neteq::codec::AudioDecoder for OpusDecoder {
    fn sample_rate(&self) -> u32 {
        OUTPUT_SAMPLE_RATE
    }

    fn channels(&self) -> u8 {
        1
    }

    fn decode(&mut self, encoded: &[u8]) -> neteq::Result<Vec<f32>> {
        // 120 ms, Opus's largest frame.
        let mut pcm = vec![0.0; OUTPUT_SAMPLE_RATE as usize * 120 / 1000];
        let count = self
            .0
            .decode_float(encoded, &mut pcm, false)
            .map_err(|e| neteq::NetEqError::DecoderError(e.to_string()))?;
        pcm.truncate(count);
        Ok(pcm)
    }
}

/// Gives one talker's packets the timestamps NetEq needs to tell a slow network
/// from someone who just stopped talking.
///
/// Mumble sends nothing while someone is quiet. If NetEq isn't told about that
/// silence, it thinks their next packet was held up, and plays their voice later
/// to make up for it. So keep a clock for each talker, and use it to timestamp
/// every packet before giving it to NetEq.
///
/// This leaves network problems to NetEq. While someone is talking, timestamps
/// say when each packet was recorded, however late it arrives. We only step in
/// once they say they've finished, as any gap after that is silence.
#[derive(Default)]
struct PacketClock {
    /// What they're saying, or last said. `None` until their first packet.
    turn: Option<Turn>,
}

/// Everything a talker sends up to and including a terminator packet.
struct Turn {
    first_frame: u64,
    first_timestamp: u32,
    last_timestamp: u32,
    last_arrived: Instant,
    is_over: bool,
}

impl PacketClock {
    /// Mumble numbers every 10 ms, whatever the packet size.
    const FRAME_SAMPLES: u32 = OUTPUT_SAMPLE_RATE / 100;

    /// NetEq's arithmetic overflows if timestamps jump by 89 s.
    const MAX_SILENCE: Duration = Duration::from_secs(60);

    /// Moves the clock on to a packet that has just arrived, and returns its
    /// timestamp. Call this once for every packet, even one with no audio, as it
    /// may be the one that ends their turn.
    fn record_arrival(&mut self, packet: &mumbo_sdk::raw_udp::Audio, now: Instant) -> u32 {
        let new_turn = |first_timestamp| Turn {
            first_frame: packet.frame_number,
            first_timestamp,
            last_timestamp: first_timestamp,
            last_arrived: now,
            is_over: false,
        };
        let mut turn = match self.turn.take() {
            None => new_turn(0),
            // Clients can restart their frame numbers between turns, so only our
            // own clock knows how long they were quiet. Numbers from before the
            // turn began mean they restarted without ending it.
            Some(previous_turn)
                if previous_turn.is_over || packet.frame_number < previous_turn.first_frame =>
            {
                let silence = (now - previous_turn.last_arrived).min(Self::MAX_SILENCE);
                let samples = silence.as_millis() as u32 * (OUTPUT_SAMPLE_RATE / 1000);
                new_turn(previous_turn.last_timestamp.wrapping_add(samples))
            }
            Some(turn) => turn,
        };

        let frames = (packet.frame_number - turn.first_frame) as u32;
        let timestamp = turn
            .first_timestamp
            .wrapping_add(frames.wrapping_mul(Self::FRAME_SAMPLES));
        turn.last_timestamp = timestamp;
        turn.last_arrived = now;
        // This packet is still part of the turn. The next one starts a new turn.
        turn.is_over = packet.is_terminator;
        self.turn = Some(turn);

        timestamp
    }
}

/// One remote talker: a jitter buffer that decodes their Opus packets.
struct Speaker {
    neteq: neteq::NetEq,
    clock: PacketClock,
    /// Only tells packets apart; NetEq orders them by timestamp.
    next_sequence: u16,

    /// Volume adjustment in decibels. 0db is no change. Negative is quieter.
    volume_adjust_db: f32,
}

impl Speaker {
    fn new() -> Result<Self, Error> {
        let mut neteq = neteq::NetEq::new(neteq::NetEqConfig {
            sample_rate: OUTPUT_SAMPLE_RATE,
            channels: 1,
            // Otherwise NetEq aims to buffer 2 s until it has measured a new
            // speaker for 500 ms, so their first phrase is late. The cost is gaps
            // when packets are often more than this late.
            max_delay_ms: 100,
            ..Default::default()
        })
        .map_err(Error::other)?;
        let decoder =
            opus::Decoder::new(OUTPUT_SAMPLE_RATE, opus::Channels::Mono).map_err(Error::other)?;
        neteq.register_decoder(OPUS_PAYLOAD_TYPE, Box::new(OpusDecoder(decoder)));
        Ok(Self {
            neteq,
            clock: PacketClock::default(),
            next_sequence: 0,
            volume_adjust_db: 0.0,
        })
    }

    fn insert_packet(&mut self, packet: &mumbo_sdk::raw_udp::Audio) -> Result<(), Error> {
        let timestamp = self.clock.record_arrival(packet, Instant::now());
        let opus_data = &packet.opus_data;
        if opus_data.is_empty() {
            // Only says the turn is over. We send these when muted mid-phrase, though
            // Mumble's server usually drops them, as it does all voice once muted.
            return Ok(());
        }
        let samples =
            opus::packet::get_nb_samples(opus_data, OUTPUT_SAMPLE_RATE).map_err(Error::other)?;
        let header = neteq::RtpHeader::new(
            self.next_sequence,
            timestamp,
            packet.sender_session,
            OPUS_PAYLOAD_TYPE,
            false,
        );
        let duration_ms = (samples * 1000 / OUTPUT_SAMPLE_RATE as usize) as u32;
        let packet = neteq::AudioPacket::new(
            header,
            opus_data.clone(),
            OUTPUT_SAMPLE_RATE,
            1,
            duration_ms,
        );
        self.neteq.insert_packet(packet).map_err(Error::other)?;
        self.next_sequence = self.next_sequence.wrapping_add(1);
        Ok(())
    }

    fn set_volume_adjust_db(&mut self, volume_db: f32) {
        self.volume_adjust_db = volume_db;
    }
}

/// Decodes the packets arriving from the server and mixes everyone talking.
pub struct Mixer {
    packets: tokio::sync::mpsc::Receiver<mumbo_sdk::raw_udp::Audio>,

    /// Receiver for volume adjustments (session ID, volume in decibels)
    volume_adjustments: watch::Receiver<HashMap<u32, f32>>,

    speakers: HashMap<u32, Speaker>,

    /// Closed once the app has handled the connection's last events, which may
    /// still play a sound. Until then, the mixer plays silence after the
    /// connection closes, rather than ending.
    call_over: tokio::sync::oneshot::Receiver<()>,
}

impl Mixer {
    /// Creates a new Mixer with the given packet receiver and volume adjustment receiver.
    pub fn new(packets: tokio::sync::mpsc::Receiver<mumbo_sdk::raw_udp::Audio>,
           volume_adjustments: watch::Receiver<HashMap<u32, f32>>,
           call_over: tokio::sync::oneshot::Receiver<()>) -> Self {
        Self {
            packets,
            volume_adjustments,
            speakers: HashMap::new(),
            call_over,
        }
    }

    fn get_or_create_speaker(map: &mut HashMap<u32, Speaker>, session: u32) -> Result<&mut Speaker, Error> {
        Ok(match map.entry(session) {
            std::collections::hash_map::Entry::Occupied(entry) => entry.into_mut(),
            std::collections::hash_map::Entry::Vacant(entry) => entry.insert(Speaker::new()?),
        })
    }

    /// Forgets voices that arrived while nothing was playing, or they'd play late.
    pub fn skip_missed(&mut self) {
        while self.packets.try_recv().is_ok() {}
        for speaker in self.speakers.values_mut() {
            speaker.neteq.flush();
        }
    }

    pub fn next_frame(&mut self) -> Result<Option<[i16; MIX_FRAME_SAMPLES]>, Error> {
        // Apply any pending volume adjustments before processing new packets.
        if self.volume_adjustments.has_changed().unwrap_or(false) {
            // Copy out so the guard drops at once: holding it while speakers are
            // created below would block the UI's writes for that long.
            let adjustments = self.volume_adjustments.borrow_and_update().clone();
            // Speakers whose entry was removed go back to full volume.
            for (session, speaker) in self.speakers.iter_mut() {
                speaker.set_volume_adjust_db(adjustments.get(session).copied().unwrap_or(0.0));
            }
            for (session, volume_db) in adjustments {
                Self::get_or_create_speaker(&mut self.speakers, session)?
                    .set_volume_adjust_db(volume_db);
            }
        }

        loop {
            match self.packets.try_recv() {
                Ok(packet) => {
                    let sender = packet.sender_session;
                    let speaker = Self::get_or_create_speaker(&mut self.speakers, sender)?;
                    if let Err(e) = speaker.insert_packet(&packet) {
                        log::warn!("Dropping audio from session {sender}: {e}");
                    }
                }
                Err(tokio::sync::mpsc::error::TryRecvError::Empty) => break,
                // Only once every queued packet has been taken: we disconnected.
                Err(tokio::sync::mpsc::error::TryRecvError::Disconnected) => {
                    if self.call_over.try_recv()
                        != Err(tokio::sync::oneshot::error::TryRecvError::Empty)
                    {
                        return Ok(None);
                    }
                    break;
                }
            }
        }
        mix_frame(&mut self.speakers).map(Some)
    }
}

/// Mixes 10 ms from every speaker who has audio buffered.
fn mix_frame(speakers: &mut HashMap<u32, Speaker>) -> Result<[i16; MIX_FRAME_SAMPLES], Error> {
    let mut sum = [0.0f32; MIX_FRAME_SAMPLES];
    for speaker in speakers.values_mut() {
        // Skip idle speakers so NetEq doesn't synthesize concealment for silence.
        if speaker.neteq.current_buffer_size_samples() == 0 {
            continue;
        }
        let audio = speaker.neteq.get_audio().map_err(Error::other)?;
        let scale_factor = db_to_linear(speaker.volume_adjust_db);
        for (out, sample) in sum.iter_mut().zip(audio.samples) {
            *out += sample * scale_factor;
        }
    }
    Ok(sum.map(|sample| (soft_clip(sample) * i16::MAX as f32) as i16))
}

/// Converts a volume in decibels to a linear scale factor.
/// https://stackoverflow.com/a/46153568/788168
fn db_to_linear(volume_db: f32) -> f32 {
    10f32.powf(volume_db / 20.0)
}

/// Passes normal levels through untouched and smoothly bends anything louder
/// (e.g. overlapping speakers) toward, but never past, full scale.
fn soft_clip(sample: f32) -> f32 {
    const THRESHOLD: f32 = 0.8;
    let magnitude = sample.abs();
    if magnitude <= THRESHOLD {
        return sample;
    }
    // tanh's slope is 1 at 0, so the curve continues the straight line at
    // THRESHOLD without a kink, and approaches 1.0 asymptotically.
    let headroom = 1.0 - THRESHOLD;
    let bent = THRESHOLD + headroom * ((magnitude - THRESHOLD) / headroom).tanh();
    bent.copysign(sample)
}

#[cfg(test)]
mod tests {
    use super::*;

    /// Opus-encodes `packets` × 20 ms of a sine tone, as a sender would. Each
    /// comes with its frame number.
    fn tone_packets(frequency: f32, amplitude: f32, packets: usize) -> Vec<(u64, Vec<u8>)> {
        const PACKET_SAMPLES: usize = 960;
        let mut encoder = opus::Encoder::new(
            OUTPUT_SAMPLE_RATE,
            opus::Channels::Mono,
            opus::Application::Voip,
        )
        .unwrap();
        (0..packets)
            .map(|packet| {
                let pcm: Vec<f32> = (0..PACKET_SAMPLES)
                    .map(|i| {
                        let t = (packet * PACKET_SAMPLES + i) as f32 / OUTPUT_SAMPLE_RATE as f32;
                        (t * frequency * std::f32::consts::TAU).sin() * amplitude
                    })
                    .collect();
                let mut encoded = [0u8; 4000];
                let len = encoder.encode_float(&pcm, &mut encoded).unwrap();
                (packet as u64 * 2, encoded[..len].to_vec())
            })
            .collect()
    }

    fn energy(frame: &[i16]) -> f32 {
        frame
            .iter()
            .map(|&s| (s as f32 / i16::MAX as f32).powi(2))
            .sum()
    }

    fn audio_packet(session: u32, frame_number: u64, opus_data: Vec<u8>) -> mumbo_sdk::raw_udp::Audio {
        mumbo_sdk::raw_udp::Audio {
            sender_session: session,
            frame_number,
            opus_data,
            ..Default::default()
        }
    }

    /// Volumes that never change: the sender is dropped right away.
    fn no_volume_adjustments() -> watch::Receiver<HashMap<u32, f32>> {
        watch::channel(HashMap::new()).1
    }

    /// For a `Mixer` that ends as soon as its connection closes.
    fn call_already_over() -> tokio::sync::oneshot::Receiver<()> {
        tokio::sync::oneshot::channel().1
    }

    /// Amplitude of the `frequency` component of 48 kHz `samples` (a single DFT bin).
    fn tone_strength(samples: &[f32], frequency: f32) -> f32 {
        let (re, im) = samples
            .iter()
            .enumerate()
            .fold((0.0, 0.0), |(re, im), (n, &x)| {
                let phase = std::f32::consts::TAU * frequency * n as f32 / OUTPUT_SAMPLE_RATE as f32;
                (re + x * phase.cos(), im - x * phase.sin())
            });
        2.0 * (re * re + im * im).sqrt() / samples.len() as f32
    }

    #[test]
    fn speaker_audio_comes_out_of_the_mix() {
        let mut speakers = HashMap::from([(7, Speaker::new().unwrap())]);
        for (frame, opus_data) in tone_packets(440.0, 0.5, 25) {
            speakers
                .get_mut(&7)
                .unwrap()
                .insert_packet(&audio_packet(7, frame, opus_data))
                .unwrap();
        }

        let total: f32 = (0..50)
            .map(|_| energy(&mix_frame(&mut speakers).unwrap()))
            .sum();

        // A 0.5-amplitude tone has mean power 0.125 per sample; 500 ms of it is
        // ~3000. Require a healthy fraction to allow for NetEq's startup delay.
        assert!(total > 500.0, "mix was nearly silent: energy {total}");
    }

    #[test]
    fn two_speakers_are_heard_together() {
        let mut speakers =
            HashMap::from([(1, Speaker::new().unwrap()), (2, Speaker::new().unwrap())]);
        // Quiet enough that the sum stays below soft_clip's threshold.
        let alice = tone_packets(440.0, 0.25, 25);
        let bob = tone_packets(1000.0, 0.25, 25);
        for ((frame, alice), (_, bob)) in alice.into_iter().zip(bob) {
            speakers
                .get_mut(&1)
                .unwrap()
                .insert_packet(&audio_packet(1, frame, alice))
                .unwrap();
            speakers
                .get_mut(&2)
                .unwrap()
                .insert_packet(&audio_packet(2, frame, bob))
                .unwrap();
        }

        let mixed: Vec<f32> = (0..50)
            .flat_map(|_| mix_frame(&mut speakers).unwrap())
            .map(|s| s as f32 / i16::MAX as f32)
            .collect();

        let (alice_level, bob_level) =
            (tone_strength(&mixed, 440.0), tone_strength(&mixed, 1000.0));
        assert!(alice_level > 0.1, "440 Hz missing from mix: {alice_level}");
        assert!(bob_level > 0.1, "1000 Hz missing from mix: {bob_level}");
        // An unrelated frequency stays near zero, so the levels above are the tones, not noise.
        assert!(tone_strength(&mixed, 3000.0) < 0.02);
    }

    #[test]
    fn idle_speaker_mixes_to_silence() {
        let mut speakers = HashMap::from([(7, Speaker::new().unwrap())]);

        let frame = mix_frame(&mut speakers).unwrap();

        assert_eq!(frame, [0; MIX_FRAME_SAMPLES]);
    }

    #[test]
    fn mixer_plays_the_packets_it_receives() {
        let (sender, receiver) = tokio::sync::mpsc::channel(64);
        let mut mixer = Mixer::new(receiver, no_volume_adjustments(), call_already_over());
        for (frame, opus_data) in tone_packets(440.0, 0.5, 25) {
            sender.try_send(audio_packet(7, frame, opus_data)).unwrap();
        }

        let total: f32 = (0..50)
            .map(|_| energy(&mixer.next_frame().unwrap().expect("still connected")))
            .sum();

        assert!(total > 500.0, "mix was nearly silent: energy {total}");
    }

    #[test]
    fn mixer_applies_a_speakers_volume_adjustment() {
        let mixed_energy = |volume_db: Option<f32>| {
            let (sender, receiver) = tokio::sync::mpsc::channel(64);
            let (volumes, volumes_rx) = watch::channel(HashMap::new());
            let mut mixer = Mixer::new(receiver, volumes_rx, call_already_over());
            if let Some(volume_db) = volume_db {
                volumes.send_modify(|volumes| {
                    volumes.insert(7, volume_db);
                });
            }
            for (frame, opus_data) in tone_packets(440.0, 0.5, 25) {
                sender.try_send(audio_packet(7, frame, opus_data)).unwrap();
            }
            (0..50)
                .map(|_| energy(&mixer.next_frame().unwrap().expect("still connected")))
                .sum::<f32>()
        };

        // -6 dB halves the amplitude, which quarters the energy. NetEq's
        // buffering varies a little from run to run, so allow some slack.
        let ratio = mixed_energy(Some(-6.0)) / mixed_energy(None);
        assert!((ratio - 0.25).abs() < 0.05, "energy ratio was {ratio}");
    }

    #[test]
    fn mixer_plays_at_full_volume_once_an_adjustment_is_removed() {
        let tone_energy = |mixer: &mut Mixer, first_frame: u64| {
            let (sender, receiver) = tokio::sync::mpsc::channel(64);
            mixer.packets = receiver;
            for (frame, opus_data) in tone_packets(440.0, 0.5, 25) {
                sender.try_send(audio_packet(7, first_frame + frame, opus_data)).unwrap();
            }
            (0..50)
                .map(|_| energy(&mixer.next_frame().unwrap().expect("still connected")))
                .sum::<f32>()
        };
        // Both mixers play a tone before the one measured, so their jitter
        // buffers are equally warmed up.
        let mut unadjusted = Mixer::new(tokio::sync::mpsc::channel(1).1, no_volume_adjustments(), call_already_over());
        tone_energy(&mut unadjusted, 0);
        let (volumes, volumes_rx) = watch::channel(HashMap::new());
        let mut mixer = Mixer::new(tokio::sync::mpsc::channel(1).1, volumes_rx, call_already_over());
        volumes.send_modify(|volumes| {
            volumes.insert(7, -6.0);
        });
        tone_energy(&mut mixer, 0);

        // As when session 7 leaves and the server hands the session to someone new.
        volumes.send_modify(|volumes| {
            volumes.remove(&7);
        });

        // Full volume is a ratio near 1, still at -6 dB near 0.25. NetEq's
        // buffering varies from run to run (CI has seen 1.16), so only check
        // which side of the halfway point it lands.
        let ratio = tone_energy(&mut mixer, 50) / tone_energy(&mut unadjusted, 50);
        assert!(ratio > 0.6, "energy ratio was {ratio}");
    }

    #[test]
    fn mixer_can_skip_voices_that_arrived_during_a_break() {
        let (sender, receiver) = tokio::sync::mpsc::channel(64);
        let mut mixer = Mixer::new(receiver, no_volume_adjustments(), call_already_over());
        let talk = || {
            for packet in tone_packets(440.0, 0.5, 25) {
                sender.try_send(audio_packet(7, packet)).unwrap();
            }
        };
        let listen = |mixer: &mut Mixer, frames: usize| -> f32 {
            (0..frames)
                .map(|_| energy(&mixer.next_frame().unwrap().expect("still connected")))
                .sum()
        };

        // Some have reached the speaker's buffer, and some are still waiting.
        talk();
        listen(&mut mixer, 5);
        talk();
        mixer.skip_missed();
        assert_eq!(listen(&mut mixer, 50), 0.0);

        talk();
        assert!(listen(&mut mixer, 50) > 500.0, "should hear new voices");
    }

    #[test]
    fn mixer_ends_when_the_connection_closes() {
        let (sender, receiver) = tokio::sync::mpsc::channel(8);
        let mut mixer = Mixer::new(receiver, no_volume_adjustments(), call_already_over());

        let idle = mixer.next_frame().unwrap().expect("connected, just quiet");
        assert_eq!(idle, [0; MIX_FRAME_SAMPLES]);

        drop(sender);
        assert!(mixer.next_frame().unwrap().is_none());
    }

    #[test]
    fn mixer_plays_silence_until_the_call_is_over() {
        let (sender, receiver) = tokio::sync::mpsc::channel(8);
        let (call_over, call_over_rx) = tokio::sync::oneshot::channel();
        let mut mixer = Mixer::new(receiver, no_volume_adjustments(), call_over_rx);

        // The connection closes before the app has handled its last events,
        // which may still play a sound.
        drop(sender);
        let idle = mixer.next_frame().unwrap().expect("the call isn't over yet");
        assert_eq!(idle, [0; MIX_FRAME_SAMPLES]);

        drop(call_over);
        assert!(mixer.next_frame().unwrap().is_none());
    }

    #[test]
    fn soft_clip_leaves_normal_levels_untouched() {
        for sample in [0.0, 0.1, -0.5, 0.79, -0.79] {
            assert_eq!(soft_clip(sample), sample);
        }
    }

    #[test]
    fn soft_clip_keeps_overlaps_below_full_scale() {
        // Mathematically the curve stays strictly below 1.0, but for large inputs
        // tanh rounds to exactly 1.0 in f32. Full scale itself is still safe.
        for sample in [0.9, 1.0, 1.5, 3.0, 100.0] {
            let clipped = soft_clip(sample);
            assert!(clipped <= 1.0, "soft_clip({sample}) = {clipped}");
            assert_eq!(soft_clip(-sample), -clipped);
        }
        assert!(
            soft_clip(1.0) < 1.0,
            "a moderate overlap should keep some headroom"
        );
    }

    #[test]
    fn soft_clip_is_smooth_and_increasing() {
        // No jump at the threshold, and louder input never comes out quieter.
        let samples: Vec<f32> = (0..=400).map(|i| i as f32 / 100.0).collect();
        for pair in samples.windows(2) {
            let (a, b) = (soft_clip(pair[0]), soft_clip(pair[1]));
            assert!(
                b >= a,
                "soft_clip decreased between {} and {}",
                pair[0],
                pair[1]
            );
            assert!(
                b - a <= 0.01 + f32::EPSILON,
                "soft_clip jumped between {} and {}",
                pair[0],
                pair[1]
            );
        }
    }

    /// How late a mixer plays each of 5 phrases, in ms, or `None` if never. The
    /// network is perfect except for `stall`. Packets are `frames_per_packet` ×
    /// 10 ms: we send 10 ms ones, and other clients may send longer ones.
    fn latencies(frames_per_packet: usize, stall: Option<crate::latency::Stall>) -> Vec<Option<f32>> {
        let (sender, receiver) = tokio::sync::mpsc::channel(512);
        let mut mixer = Mixer::new(receiver, no_volume_adjustments(), call_already_over());
        let mut encoder =
            opus::Encoder::new(OUTPUT_SAMPLE_RATE, opus::Channels::Mono, opus::Application::Voip)
                .unwrap();
        let mut packet = Vec::new();
        let mut frame_number = 0;
        let mut talking = false;

        let latencies = crate::latency::measure::<Error>(
            5,
            stall,
            |frame| {
                packet.extend_from_slice(frame);
                if packet.len() == frames_per_packet * MIX_FRAME_SAMPLES {
                    // Like a client whose voice detection is perfect. It ends each
                    // turn with the first silent packet.
                    let is_voice = packet.iter().any(|sample| *sample != 0.0);
                    if is_voice || talking {
                        let opus_data = encoder.encode_vec_float(&packet, 4000).unwrap();
                        sender
                            .try_send(mumbo_sdk::raw_udp::Audio {
                                is_terminator: !is_voice,
                                ..audio_packet(7, frame_number, opus_data)
                            })
                            .unwrap();
                    }
                    talking = is_voice;
                    packet.clear();
                    frame_number += frames_per_packet as u64;
                }
                Ok(())
            },
            || Ok(mixer.next_frame()?.expect("still connected").to_vec()),
        )
        .unwrap();
        println!("{frames_per_packet}0 ms packets, {stall:?}: {latencies:.0?} ms late");
        latencies
    }

    /// Checks the phrases from `skip` on, for 10 ms and 20 ms packets.
    fn assert_prompt(stall: Option<crate::latency::Stall>, skip: usize) {
        // Generous, as CI machines can be slow. It's normally under 150 ms.
        const MAX_LATENCY_MS: f32 = 200.0;
        std::thread::scope(|scope| {
            for frames_per_packet in [1, 2] {
                scope.spawn(move || {
                    let latencies = latencies(frames_per_packet, stall);
                    assert!(
                        latencies[skip..].iter().all(|ms| ms.is_some_and(|ms| ms < MAX_LATENCY_MS)),
                        "{frames_per_packet}0 ms packets: {latencies:.0?}"
                    );
                });
            }
        });
    }

    #[test]
    fn voices_are_heard_promptly_once_a_call_is_going() {
        assert_prompt(None, 1);
    }

    #[test]
    fn the_first_phrase_is_heard_promptly() {
        assert_prompt(None, 0);
    }

    #[test]
    fn voices_are_prompt_again_after_a_stall() {
        // During the second phrase, which may be garbled as NetEq catches up.
        assert_prompt(Some(crate::latency::Stall { at_ms: 2600, for_ms: 800 }), 2);
    }

    #[test]
    fn a_blip_between_phrases_is_not_mistaken_for_a_slow_network() {
        let mut speaker = Speaker::new().unwrap();
        // Our usual limit would make a 900 ms mistake look like a slow CI machine.
        assert_eq!(speaker.neteq.set_maximum_delay(2000), 2000);
        let (_, opus_data) = tone_packets(440.0, 0.5, 1).remove(0);
        // A phrase, a blip and another phrase, as frame numbers.
        let said = [0..150, 240..267, 357..467];

        let start = Instant::now();
        for frame in 0..467 {
            if let Some(said) = said.iter().find(|said| said.contains(&frame))
                && frame % 2 == 0
            {
                let packet = mumbo_sdk::raw_udp::Audio {
                    is_terminator: frame + 2 >= said.end,
                    ..audio_packet(7, frame, opus_data.clone())
                };
                speaker.insert_packet(&packet).unwrap();
            }
            speaker.neteq.get_audio().unwrap();
            let next = Duration::from_millis((frame + 1) * 10);
            std::thread::sleep((start + next).saturating_duration_since(Instant::now()));
        }

        // It's normally 20 ms, or 900 ms if the pauses look like delays.
        let delay_ms = speaker.neteq.target_delay_ms();
        assert!(delay_ms < 400, "NetEq is holding back {delay_ms} ms");
    }

    fn terminator(frame_number: u64) -> mumbo_sdk::raw_udp::Audio {
        mumbo_sdk::raw_udp::Audio {
            is_terminator: true,
            ..audio_packet(7, frame_number, Vec::new())
        }
    }

    fn voice(frame_number: u64) -> mumbo_sdk::raw_udp::Audio {
        audio_packet(7, frame_number, Vec::new())
    }

    /// Timestamps, in ms, of packets given with when they arrived, in ms.
    fn timestamps_ms<const N: usize>(
        packets: [(mumbo_sdk::raw_udp::Audio, u64); N],
    ) -> [u32; N] {
        let mut clock = PacketClock::default();
        let start = Instant::now();
        packets.map(|(packet, at_ms)| {
            let timestamp = clock.record_arrival(&packet, start + Duration::from_millis(at_ms));
            timestamp / (OUTPUT_SAMPLE_RATE / 1000)
        })
    }

    #[test]
    fn neteq_sees_every_delay_within_a_turn() {
        // One is 900 ms late, one is lost, and the last two swap places.
        assert_eq!(
            timestamps_ms([
                (voice(500), 0),
                (voice(501), 910),
                (voice(503), 930),
                (voice(505), 950),
                (voice(504), 951),
            ]),
            [0, 10, 30, 50, 40]
        );
    }

    #[test]
    fn silence_between_turns_is_not_a_delay() {
        // Whether their count carries on, stands still or restarts.
        for next in [601, 502, 1] {
            assert_eq!(
                timestamps_ms([
                    (voice(500), 0),
                    (terminator(501), 10),
                    (voice(next), 1010),
                    (voice(next + 1), 1020),
                ]),
                [0, 10, 1010, 1020],
                "next frame number {next}"
            );
        }
    }

    #[test]
    fn a_client_can_restart_its_count_without_ending_its_turn() {
        assert_eq!(
            timestamps_ms([(voice(500), 0), (voice(1), 1000), (voice(2), 1010)]),
            [0, 1000, 1010]
        );
    }

    #[test]
    fn a_terminator_without_audio_ends_a_turn() {
        let mut speaker = Speaker::new().unwrap();
        let (_, opus_data) = tone_packets(440.0, 0.5, 1).remove(0);
        speaker.insert_packet(&audio_packet(7, 0, opus_data)).unwrap();

        speaker.insert_packet(&terminator(2)).unwrap();

        assert!(speaker.clock.turn.unwrap().is_over);
    }

    #[test]
    fn a_speaker_is_heard_after_a_long_silence() {
        let mut speaker = Speaker::new().unwrap();
        let packets = tone_packets(440.0, 0.5, 25);
        speaker.insert_packet(&audio_packet(7, 0, packets[0].1.clone())).unwrap();
        speaker.insert_packet(&terminator(2)).unwrap();
        // As if that was 2 minutes ago.
        let turn = speaker.clock.turn.as_mut().unwrap();
        turn.last_arrived = turn.last_arrived.checked_sub(Duration::from_secs(120)).unwrap();
        for (frame, opus_data) in packets {
            speaker.insert_packet(&audio_packet(7, frame, opus_data)).unwrap();
        }

        let mut speakers = HashMap::from([(7, speaker)]);
        let total: f32 = (0..50)
            .map(|_| energy(&mix_frame(&mut speakers).unwrap()))
            .sum();
        assert!(total > 500.0, "mix was nearly silent: energy {total}");
    }
}
