//! Measures how late a voice is heard, for tests and `contrib/latency-meter`.
//!
//! Someone says a few phrases, each ending in a marker: a short chirp that can
//! be found again in what the listener hears, even after Opus and NetEq have
//! changed it.

use std::{
    collections::VecDeque,
    f32::consts::TAU,
    thread,
    time::{Duration, Instant},
};

pub const SAMPLE_RATE: usize = 48_000;
const SAMPLES_PER_MS: usize = SAMPLE_RATE / 1000;
const FRAME_MS: usize = 10;
const FRAME_SAMPLES: usize = FRAME_MS * SAMPLES_PER_MS;

/// From the start of one phrase to the start of the next. Anything later than
/// this would be mistaken for the next phrase.
pub const PHRASE_PERIOD_MS: usize = 2500;
/// Where the marker is in each phrase. It comes last, so that on a recording of
/// both the talker and the listener, the talker is quiet by the time the
/// listener hears it.
pub const MARKER_AT_MS: usize = 600;
pub const MARKER_MS: usize = 40;

/// How closely a sound must match the marker, from 0 to 1.
const MIN_MATCH: f32 = 0.5;

/// `phrases` phrases with silence between them, at `SAMPLE_RATE`.
pub fn speech(phrases: usize) -> Vec<f32> {
    let mut samples = vec![0.0; phrases * PHRASE_PERIOD_MS * SAMPLES_PER_MS];
    for phrase in samples.chunks_mut(PHRASE_PERIOD_MS * SAMPLES_PER_MS) {
        let (voice, rest) = phrase.split_at_mut(MARKER_AT_MS * SAMPLES_PER_MS);
        for (i, sample) in voice.iter_mut().enumerate() {
            *sample = voice_at(i as f32 / SAMPLE_RATE as f32);
        }
        let marker = marker(SAMPLE_RATE);
        rest[..marker.len()].copy_from_slice(&marker);
    }
    samples
}

/// Speech-like, or our voice detector wouldn't send it: a 140 Hz voice with
/// harmonics, pulsing at a syllable-ish 4 Hz.
fn voice_at(t: f32) -> f32 {
    let envelope = 0.5 + 0.5 * (t * 4.0 * TAU).sin();
    let voice: f32 = (1..25)
        .map(|k| (t * 140.0 * k as f32 * TAU).sin() / k as f32)
        .sum();
    0.15 * envelope * voice
}

/// Rises from 500 to 2500 Hz, which voice codecs keep.
fn marker(sample_rate: usize) -> Vec<f32> {
    let length = MARKER_MS as f32 / 1000.0;
    (0..MARKER_MS * sample_rate / 1000)
        .map(|i| {
            let t = i as f32 / sample_rate as f32;
            let fade = (t / length * TAU / 2.0).sin();
            0.5 * fade * (TAU * (500.0 * t + 2000.0 * t * t / (2.0 * length))).sin()
        })
        .collect()
}

/// Finds the best match for the marker that starts within `window_ms` of
/// `recording` (at `SAMPLE_RATE`). Returns when it starts, in ms.
pub fn find_marker(recording: &[f32], window_ms: std::ops::Range<usize>) -> Option<f32> {
    // Searching at 8 kHz is far quicker, and still accurate to 1/8 ms.
    const STEP: usize = 6;
    let start = (window_ms.start * SAMPLES_PER_MS).min(recording.len());
    let end = ((window_ms.end + MARKER_MS) * SAMPLES_PER_MS).min(recording.len());
    let sound: Vec<f32> = recording[start..end]
        .as_chunks::<STEP>()
        .0
        .iter()
        .map(|chunk| chunk.iter().sum::<f32>() / STEP as f32)
        .collect();
    let marker = marker(SAMPLE_RATE / STEP);
    let energy = |samples: &[f32]| samples.iter().map(|s| s * s).sum::<f32>();
    let marker_energy = energy(&marker);

    let (position, score) = sound
        .windows(marker.len())
        .map(|window| {
            let product: f32 = window.iter().zip(&marker).map(|(a, b)| a * b).sum();
            // Some devices flip the signal, which sounds the same. The small
            // constant stops near-silence from matching.
            product.abs() / (energy(window) * marker_energy + 1e-9).sqrt()
        })
        .enumerate()
        .max_by(|(_, a), (_, b)| a.total_cmp(b))?;
    (score >= MIN_MATCH)
        .then(|| (start + position * STEP) as f32 / SAMPLES_PER_MS as f32)
}

/// Everything said from `at_ms` is held back, then arrives at once `for_ms`
/// later, like on a phone whose Wi-Fi cuts out.
#[derive(Clone, Copy, Debug)]
pub struct Stall {
    pub at_ms: usize,
    pub for_ms: usize,
}

/// Says `phrases` phrases in real time, as NetEq goes by the real clock.
///
/// `talk` is given each 10 ms once it has been said, and `listen` returns the
/// next 10 ms to play. Returns how many ms late each phrase was heard, or `None`
/// if it wasn't.
pub fn measure<E>(
    phrases: usize,
    stall: Option<Stall>,
    mut talk: impl FnMut(&[f32]) -> Result<(), E>,
    mut listen: impl FnMut() -> Result<Vec<i16>, E>,
) -> Result<Vec<Option<f32>>, E> {
    let speech = speech(phrases);
    let mut waiting = VecDeque::new();
    let mut heard = Vec::with_capacity(speech.len());

    let start = Instant::now();
    for (n, frame) in speech.chunks(FRAME_SAMPLES).enumerate() {
        heard.extend(listen()?.into_iter().map(|s| s as f32 / i16::MAX as f32));

        let now_ms = (n + 1) * FRAME_MS;
        let now = Duration::from_millis(now_ms as u64);
        thread::sleep((start + now).saturating_duration_since(Instant::now()));

        waiting.push_back(frame);
        let stalled = stall.is_some_and(|s| (s.at_ms..s.at_ms + s.for_ms).contains(&now_ms));
        while !stalled && let Some(frame) = waiting.pop_front() {
            talk(frame)?;
        }
    }

    Ok((0..phrases)
        .map(|phrase| {
            let said = phrase * PHRASE_PERIOD_MS + MARKER_AT_MS;
            let next = said + PHRASE_PERIOD_MS;
            find_marker(&heard, said..next).map(|at| at - said as f32)
        })
        .collect())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn finds_a_quiet_delayed_marker_in_noise() {
        const DELAY_MS: usize = 321;
        let speech = speech(1);
        let mut seed = 1u32;
        let recording: Vec<f32> = (0..speech.len())
            .map(|i| {
                seed = seed.wrapping_mul(1_664_525).wrapping_add(1_013_904_223);
                let noise = ((seed >> 16) as f32 / 32768.0 - 1.0) * 0.005;
                let copy = i.checked_sub(DELAY_MS * SAMPLES_PER_MS);
                noise + copy.map_or(0.0, |i| speech[i] * 0.1)
            })
            .collect();

        let found = find_marker(&recording, 0..PHRASE_PERIOD_MS).expect("not found");
        let expected = (MARKER_AT_MS + DELAY_MS) as f32;
        assert!((found - expected).abs() < 1.0, "found at {found} ms, not {expected}");
    }

    #[test]
    fn does_not_mistake_a_voice_or_silence_for_the_marker() {
        let speech = speech(1);
        let voice_only = &speech[..MARKER_AT_MS * SAMPLES_PER_MS];
        assert_eq!(find_marker(voice_only, 0..MARKER_AT_MS), None);
        assert_eq!(find_marker(&[0.0; SAMPLE_RATE], 0..1000), None);
    }
}
