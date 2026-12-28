//! Turns microphone audio into packets to send.

use std::io::Error;

pub const MIC_SAMPLE_RATE: u32 = 48_000;

/// 10 ms at 48 kHz: the frame size for microphone input.
pub const MIC_FRAME_SAMPLES: usize = MIC_SAMPLE_RATE as usize / 100;

/// More than Opus ever needs for one frame.
const MAX_PACKET_BYTES: usize = 4000;

/// One mic frame, encoded.
pub struct MicPacket {
    pub opus_data: Vec<u8>,
    pub frame_counter: u64,
    /// Whether this is the last packet before a silence.
    pub is_terminator: bool,
}

/// Decides when someone is talking, and encodes what they say.
pub struct MicInput {
    encoder: opus::Encoder,
    speech_detector: SpeechDetector,
    voice_gate: VoiceGate,
    frame_counter: u64,
}

impl MicInput {
    pub fn new() -> Result<Self, Error> {
        let encoder = opus::Encoder::new(
            MIC_SAMPLE_RATE,
            opus::Channels::Mono,
            opus::Application::Voip,
        )
        .map_err(Error::other)?;
        Ok(Self {
            encoder,
            speech_detector: SpeechDetector::new(),
            voice_gate: VoiceGate::default(),
            frame_counter: 0,
        })
    }

    /// Takes the next 10 ms, which should already have echo and noise removed.
    /// Returns `None` if nobody is talking.
    pub fn process(
        &mut self,
        processed: &[f32; MIC_FRAME_SAMPLES],
    ) -> Result<Option<MicPacket>, Error> {
        // Counts unsent frames too, so the frame number keeps tracking time
        // across silence.
        let frame_counter = self.frame_counter;
        self.frame_counter += 1;

        let transmit = self
            .voice_gate
            .update(self.speech_detector.is_speech(processed));
        if transmit == Transmit::Skip {
            return Ok(None);
        }
        if transmit == Transmit::Start {
            // Start each burst fresh rather than from the end of the previous
            // one, which may have been minutes ago.
            self.encoder.reset_state().map_err(Error::other)?;
        }

        let opus_data = self
            .encoder
            .encode_vec_float(processed, MAX_PACKET_BYTES)
            .map_err(Error::other)?;
        Ok(Some(MicPacket {
            opus_data,
            frame_counter,
            is_terminator: transmit == Transmit::End,
        }))
    }
}

/// How long to keep sending after speech stops, so pauses between words and
/// quiet word endings aren't cut off: 250 ms of 10 ms mic frames.
const VOICE_HOLD_FRAMES: usize = 25;

/// Detects speech in 10 ms mic frames, using the neural voice detector sonora
/// runs internally for its gain control.
struct SpeechDetector(sonora_agc2::vad_wrapper::VoiceActivityDetectorWrapper);

impl SpeechDetector {
    fn new() -> Self {
        Self(sonora_agc2::vad_wrapper::VoiceActivityDetectorWrapper::new(
            sonora_simd::detect_backend(),
            MIC_SAMPLE_RATE as i32,
        ))
    }

    fn is_speech(&mut self, frame: &[f32; MIC_FRAME_SAMPLES]) -> bool {
        // Like WebRTC, sonora's internals scale floats like i16 samples, not to
        // [-1, 1]; unscaled audio reads as silence.
        let scaled: [f32; MIC_FRAME_SAMPLES] = std::array::from_fn(|i| frame[i] * 32768.0);
        self.0.analyze(&scaled) > 0.5
    }
}

/// What to do with a mic frame.
#[derive(Debug, PartialEq)]
enum Transmit {
    /// Not talking: send nothing.
    Skip,
    /// The first frame of a burst.
    Start,
    Continue,
    /// The last frame of a burst, marked as a terminator.
    End,
}

/// Decides which mic frames to send: speech, plus a short hold after it.
#[derive(Default)]
struct VoiceGate {
    /// Frames since speech was last heard, while a burst is in progress.
    frames_since_speech: Option<usize>,
}

impl VoiceGate {
    fn update(&mut self, is_speech: bool) -> Transmit {
        match (self.frames_since_speech, is_speech) {
            (None, false) => Transmit::Skip,
            (None, true) => {
                self.frames_since_speech = Some(0);
                Transmit::Start
            }
            (Some(_), true) => {
                self.frames_since_speech = Some(0);
                Transmit::Continue
            }
            (Some(frames), false) if frames + 1 >= VOICE_HOLD_FRAMES => {
                self.frames_since_speech = None;
                Transmit::End
            }
            (Some(frames), false) => {
                self.frames_since_speech = Some(frames + 1);
                Transmit::Continue
            }
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    /// What gets sent for these frames.
    fn send(mic: &mut MicInput, frames: &[[f32; MIC_FRAME_SAMPLES]]) -> Vec<MicPacket> {
        frames
            .iter()
            .filter_map(|frame| mic.process(frame).unwrap())
            .collect()
    }

    fn silence(frames: usize) -> Vec<[f32; MIC_FRAME_SAMPLES]> {
        vec![[0.0; MIC_FRAME_SAMPLES]; frames]
    }

    #[test]
    fn silence_is_not_sent() {
        let mut mic = MicInput::new().unwrap();
        assert!(send(&mut mic, &silence(50)).is_empty());
    }

    #[test]
    fn what_is_said_can_be_heard() {
        let mut mic = MicInput::new().unwrap();
        let mut decoder = opus::Decoder::new(MIC_SAMPLE_RATE, opus::Channels::Mono).unwrap();

        let mut loudest = 0.0f32;
        for packet in send(&mut mic, &voiced_frames(50)) {
            let mut heard = [0.0f32; MIC_FRAME_SAMPLES];
            let samples = decoder
                .decode_float(&packet.opus_data, &mut heard, false)
                .unwrap();
            assert_eq!(samples, MIC_FRAME_SAMPLES);
            loudest = heard.iter().fold(loudest, |max, s| max.max(s.abs()));
        }
        assert!(loudest > 0.1, "peaked at {loudest}");
    }

    #[test]
    fn only_the_last_packet_of_a_burst_is_a_terminator() {
        let mut mic = MicInput::new().unwrap();
        let mut packets = send(&mut mic, &voiced_frames(50));
        packets.extend(send(&mut mic, &silence(100)));

        let last = packets.pop().expect("nothing was sent");
        assert!(last.is_terminator);
        assert!(packets.iter().all(|packet| !packet.is_terminator));
    }

    #[test]
    fn frame_numbers_keep_counting_through_silence() {
        let mut mic = MicInput::new().unwrap();
        send(&mut mic, &silence(100));
        let packets = send(&mut mic, &voiced_frames(50));

        // The detector needs a frame or two to react.
        let first = packets[0].frame_counter;
        assert!((100..105).contains(&first), "started at {first}");
        for (n, packet) in packets.iter().enumerate() {
            assert_eq!(packet.frame_counter, first + n as u64);
        }
    }

    /// 10 ms frames of a speech-like sound: a 140 Hz voice with harmonics,
    /// pulsing at a syllable-ish 4 Hz.
    fn voiced_frames(frames: usize) -> Vec<[f32; MIC_FRAME_SAMPLES]> {
        (0..frames)
            .map(|frame| {
                std::array::from_fn(|i| {
                    let t = (frame * MIC_FRAME_SAMPLES + i) as f32 / MIC_SAMPLE_RATE as f32;
                    let envelope = 0.5 + 0.5 * (t * 4.0 * std::f32::consts::TAU).sin();
                    let voice: f32 = (1..25)
                        .map(|k| (t * 140.0 * k as f32 * std::f32::consts::TAU).sin() / k as f32)
                        .sum();
                    0.15 * envelope * voice
                })
            })
            .collect()
    }

    #[test]
    fn speech_detector_hears_a_voice() {
        let mut detector = SpeechDetector::new();

        let speech = voiced_frames(10)
            .iter()
            .filter(|frame| detector.is_speech(frame))
            .count();

        // The detector needs a frame or two to react.
        assert!(speech >= 8, "only {speech} of 10 voiced frames were speech");
    }

    #[test]
    fn speech_detector_ignores_silence() {
        let mut detector = SpeechDetector::new();

        let speech = (0..10)
            .filter(|_| detector.is_speech(&[0.0; MIC_FRAME_SAMPLES]))
            .count();

        assert_eq!(speech, 0);
    }

    #[test]
    fn voice_gate_sends_nothing_while_silent() {
        let mut gate = VoiceGate::default();

        assert_eq!(gate.update(false), Transmit::Skip);
        assert_eq!(gate.update(false), Transmit::Skip);
    }

    #[test]
    fn voice_gate_bridges_pauses_shorter_than_the_hold() {
        let mut gate = VoiceGate::default();

        assert_eq!(gate.update(true), Transmit::Start);
        for _ in 0..VOICE_HOLD_FRAMES - 1 {
            assert_eq!(gate.update(false), Transmit::Continue);
        }
        assert_eq!(
            gate.update(true),
            Transmit::Continue,
            "the pause should not end the burst"
        );
    }

    #[test]
    fn voice_gate_ends_the_burst_after_the_hold() {
        let mut gate = VoiceGate::default();

        gate.update(true);
        let after: Vec<Transmit> = (0..VOICE_HOLD_FRAMES + 1)
            .map(|_| gate.update(false))
            .collect();

        assert!(
            after[..VOICE_HOLD_FRAMES - 1]
                .iter()
                .all(|t| *t == Transmit::Continue),
            "{after:?}"
        );
        assert_eq!(
            after[VOICE_HOLD_FRAMES - 1..],
            [Transmit::End, Transmit::Skip]
        );
        assert_eq!(
            gate.update(true),
            Transmit::Start,
            "new speech starts a new burst"
        );
    }
}
