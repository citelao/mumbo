use std::io::Error;

use ringbuf::traits::Producer;
use sonora::AudioProcessing;

use crate::PipelineError;

pub use mumbo_core::mixer::Mixer;

/// Speakers are mixed and played at 48 kHz mono, whatever the output device runs at.
pub const SPEAKER_SAMPLE_RATE: u32 = 48_000;

/// 10 ms at 48 kHz: the frame size a `SpeakerSource` produces.
pub const SPEAKER_FRAME_SAMPLES: usize = SPEAKER_SAMPLE_RATE as usize / 100;

/// Playback is topped up to this level each tick. NetEq absorbs network jitter,
/// so this only needs to cover timer slop. It is also audio queued between the
/// mixer and the sound card, so it adds directly to playback latency.
pub const PLAYBACK_QUEUE_SAMPLES: usize = SPEAKER_SAMPLE_RATE as usize / 1000 * 40;

/// What the module plays: the mixed audio of everyone who is talking.
pub trait SpeakerSource: Send {
    /// The next 10 ms to play. `None` means there will be no more (e.g. the
    /// connection closed), which stops the module.
    fn next_frame(&mut self) -> Result<Option<[i16; SPEAKER_FRAME_SAMPLES]>, Error>;
}

impl<F> SpeakerSource for F
where
    F: FnMut() -> Result<Option<[i16; SPEAKER_FRAME_SAMPLES]>, Error> + Send,
{
    fn next_frame(&mut self) -> Result<Option<[i16; SPEAKER_FRAME_SAMPLES]>, Error> {
        self()
    }
}

impl SpeakerSource for Mixer {
    fn next_frame(&mut self) -> Result<Option<[i16; SPEAKER_FRAME_SAMPLES]>, Error> {
        Mixer::next_frame(self)
    }
}

/// A short sound, such as a notification, to mix over the call. Decoded once,
/// up front, so playing it costs nothing but mixing.
#[derive(Clone)]
pub struct Cue(std::sync::Arc<[i16]>);

impl Cue {
    /// Decodes an MP3 to 48 kHz mono. Cues are not resampled, so other rates are refused.
    pub fn from_mp3(bytes: &'static [u8]) -> Result<Self, PipelineError> {
        use symphonia::core::{
            codecs::audio::AudioDecoderOptions,
            formats::{FormatOptions, TrackType, probe::Hint},
            io::MediaSourceStream,
            meta::MetadataOptions,
        };

        let source =
            MediaSourceStream::new(Box::new(std::io::Cursor::new(bytes)), Default::default());
        let mut hint = Hint::new();
        hint.with_extension("mp3");
        let mut format = symphonia::default::get_probe().probe(
            &hint,
            source,
            FormatOptions::default(),
            MetadataOptions::default(),
        )?;
        let track = format
            .default_track(TrackType::Audio)
            .ok_or_else(|| PipelineError::UnusableSound("no audio track".into()))?;
        let track_id = track.id;
        let params = track
            .codec_params
            .as_ref()
            .and_then(|params| params.audio())
            .ok_or_else(|| PipelineError::UnusableSound("no audio codec".into()))?;
        let mut decoder = symphonia::default::get_codecs()
            .make_audio_decoder(params, &AudioDecoderOptions::default())?;

        let mut mono = Vec::new();
        let mut interleaved: Vec<f32> = Vec::new();
        while let Some(packet) = format.next_packet()? {
            if packet.track_id != track_id {
                continue;
            }
            let decoded = decoder.decode(&packet)?;
            let rate = decoded.spec().rate();
            if rate != SPEAKER_SAMPLE_RATE {
                return Err(PipelineError::UnusableSound(format!(
                    "plays at {rate} Hz, not {SPEAKER_SAMPLE_RATE} Hz"
                )));
            }
            let channels = decoded.spec().channels().count();
            interleaved.resize(decoded.samples_interleaved(), 0.0);
            decoded.copy_to_slice_interleaved(&mut interleaved);
            mono.extend(interleaved.chunks(channels).map(|frame| {
                let sample = frame.iter().sum::<f32>() / channels as f32;
                (sample.clamp(-1.0, 1.0) * i16::MAX as f32) as i16
            }));
        }
        Ok(Self(mono.into()))
    }

    pub fn duration(&self) -> std::time::Duration {
        std::time::Duration::from_secs_f64(self.0.len() as f64 / SPEAKER_SAMPLE_RATE as f64)
    }
}

/// What to do with a cue when another is already playing.
#[derive(Debug, Clone, Copy, Default, PartialEq, Eq)]
pub enum PlayBehavior {
    /// Skip it, so bursts of events don't stack up sounds.
    #[default]
    IfIdle,
    /// Play it anyway, mixed over the others.
    Overlap,
}

/// Starts `cue` if `behavior` allows it.
pub fn start_cue(cues: &mut Vec<PlayingCue>, cue: &Cue, behavior: PlayBehavior) {
    if behavior == PlayBehavior::IfIdle && !cues.is_empty() {
        log::debug!("Skipping a cue: {} already playing", cues.len());
        return;
    }
    cues.push(PlayingCue {
        samples: cue.0.clone(),
        position: 0,
    });
}

pub struct PlayingCue {
    samples: std::sync::Arc<[i16]>,
    position: usize,
}

impl PlayingCue {
    /// Whether this is a playback of `cue`.
    pub fn is_of(&self, cue: &Cue) -> bool {
        std::sync::Arc::ptr_eq(&self.samples, &cue.0)
    }
}

/// Adds the next 10 ms of every playing cue to `frame`, and forgets cues that have finished.
fn mix_cues(frame: &mut [i16; SPEAKER_FRAME_SAMPLES], cues: &std::sync::Mutex<Vec<PlayingCue>>) {
    let mut cues = cues.lock().unwrap();
    for cue in cues.iter_mut() {
        let rest = &cue.samples[cue.position..];
        for (out, sample) in frame.iter_mut().zip(rest) {
            *out = out.saturating_add(*sample);
        }
        cue.position += rest.len().min(SPEAKER_FRAME_SAMPLES);
    }
    cues.retain(|cue| cue.position < cue.samples.len());
}

/// Tops `output` up to `target_samples` from `speakers`, with any `cues` mixed
/// in. Everything played also goes to the echo canceller as its reference, so
/// the mic can subtract it. Cues play on after the source ends, e.g. a sound
/// for the call ending. Returns `false` once both have finished.
pub fn top_up_output(
    output: &mut impl Producer<Item = i16>,
    target_samples: usize,
    speakers: &mut impl SpeakerSource,
    cues: &std::sync::Mutex<Vec<PlayingCue>>,
    apm: &mut AudioProcessing,
) -> Result<bool, PipelineError> {
    while output.occupied_len() < target_samples {
        let mut frame = match speakers.next_frame()? {
            Some(frame) => frame,
            None if !cues.lock().unwrap().is_empty() => [0; SPEAKER_FRAME_SAMPLES],
            None => return Ok(false),
        };
        mix_cues(&mut frame, cues);
        let mut played = [0i16; SPEAKER_FRAME_SAMPLES];
        apm.process_render_i16(&frame, &mut played)?;
        output.push_slice(&played);
    }
    Ok(true)
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::mic::audio_processing;
    use ringbuf::{
        HeapRb,
        traits::{Consumer, Observer, Split},
    };
    use sonora::{Config, config::EchoCanceller};

    #[test]
    fn if_idle_cues_only_start_when_nothing_is_playing() {
        let cue = Cue(vec![1; 10].into());
        let mut cues = Vec::new();

        start_cue(&mut cues, &cue, PlayBehavior::IfIdle);
        assert_eq!(cues.len(), 1);
        start_cue(&mut cues, &cue, PlayBehavior::IfIdle);
        assert_eq!(cues.len(), 1, "dropped while another cue plays");
        start_cue(&mut cues, &cue, PlayBehavior::Overlap);
        assert_eq!(cues.len(), 2, "overlapping cues always start");
    }

    #[test]
    fn cues_are_added_to_the_frame_until_they_finish() {
        let cues = std::sync::Mutex::new(vec![PlayingCue {
            samples: vec![100; SPEAKER_FRAME_SAMPLES + 10].into(),
            position: 0,
        }]);

        let mut frame = [5i16; SPEAKER_FRAME_SAMPLES];
        mix_cues(&mut frame, &cues);
        assert!(frame.iter().all(|&s| s == 105));

        // Only 10 samples are left, so the rest of the frame is untouched.
        let mut frame = [5i16; SPEAKER_FRAME_SAMPLES];
        mix_cues(&mut frame, &cues);
        assert!(frame[..10].iter().all(|&s| s == 105));
        assert!(frame[10..].iter().all(|&s| s == 5));
        assert!(cues.lock().unwrap().is_empty());
    }

    #[test]
    fn cues_play_on_after_the_speakers_end() {
        let (mut producer, mut consumer) = ring(4800);
        let mut apm = audio_processing(Config::default());
        let mut speakers = || -> Result<Option<[i16; SPEAKER_FRAME_SAMPLES]>, Error> { Ok(None) };
        let cues = std::sync::Mutex::new(vec![PlayingCue {
            samples: vec![100; SPEAKER_FRAME_SAMPLES].into(),
            position: 0,
        }]);

        let more = top_up_output(&mut producer, 1, &mut speakers, &cues, &mut apm).unwrap();

        assert!(more, "still playing the cue");
        assert_eq!(consumer.occupied_len(), SPEAKER_FRAME_SAMPLES);
        consumer.clear();
        let more = top_up_output(&mut producer, 1, &mut speakers, &cues, &mut apm).unwrap();
        assert!(!more, "the cue has finished");
    }

    type Frame = [i16; SPEAKER_FRAME_SAMPLES];

    fn ring(capacity: usize) -> (ringbuf::HeapProd<i16>, ringbuf::HeapCons<i16>) {
        HeapRb::<i16>::new(capacity).split()
    }

    #[test]
    fn top_up_fills_the_ring_to_the_target_with_whole_frames() {
        let (mut producer, mut consumer) = ring(4800);
        let mut apm = audio_processing(Config::default());
        let mut speakers = || Ok(Some([1000i16; SPEAKER_FRAME_SAMPLES]));

        let more = top_up_output(
            &mut producer,
            1000,
            &mut speakers,
            &std::sync::Mutex::default(),
            &mut apm,
        )
        .unwrap();

        assert!(more);
        // 1000 isn't a whole number of 480-sample frames: it stops at the first level above.
        assert_eq!(consumer.occupied_len(), 3 * SPEAKER_FRAME_SAMPLES);
        let mut played = vec![0i16; consumer.occupied_len()];
        consumer.pop_slice(&mut played);
        assert!(
            played.iter().all(|&s| s == 1000),
            "the speakers' audio should pass through unchanged"
        );
    }

    #[test]
    fn top_up_does_nothing_when_the_ring_is_already_full_enough() {
        let (mut producer, consumer) = ring(4800);
        producer.push_slice(&[0i16; 2000]);
        let mut apm = audio_processing(Config::default());
        let mut asked = 0;
        let mut speakers = || {
            asked += 1;
            Ok(Some([0i16; SPEAKER_FRAME_SAMPLES]))
        };

        assert!(
            top_up_output(
                &mut producer,
                1000,
                &mut speakers,
                &std::sync::Mutex::default(),
                &mut apm
            )
            .unwrap()
        );

        assert_eq!(asked, 0);
        assert_eq!(consumer.occupied_len(), 2000);
    }

    #[test]
    fn top_up_reports_when_the_speakers_have_ended() {
        let (mut producer, consumer) = ring(4800);
        let mut apm = audio_processing(Config::default());
        let mut frames_left = 2;
        let mut speakers = || {
            Ok(if frames_left > 0 {
                frames_left -= 1;
                Some([5i16; SPEAKER_FRAME_SAMPLES])
            } else {
                None
            })
        };

        let more = top_up_output(
            &mut producer,
            4000,
            &mut speakers,
            &std::sync::Mutex::default(),
            &mut apm,
        )
        .unwrap();

        assert!(!more);
        assert_eq!(
            consumer.occupied_len(),
            2 * SPEAKER_FRAME_SAMPLES,
            "frames before the end are still played"
        );
    }

    #[test]
    fn top_up_passes_source_errors_on() {
        let (mut producer, _consumer) = ring(4800);
        let mut apm = audio_processing(Config::default());
        let mut speakers =
            || -> Result<Option<Frame>, Error> { Err(Error::other("decoder broke")) };

        let result = top_up_output(
            &mut producer,
            1000,
            &mut speakers,
            &std::sync::Mutex::default(),
            &mut apm,
        );

        assert!(matches!(result, Err(PipelineError::Io(_))));
    }

    /// Plays noise from "the other end" and models the room as a delayed,
    /// quieter copy of it reaching the mic. Returns how much of that echo is
    /// left in the processed mic audio over the last second (1.0 = all of it).
    fn echo_remaining(feed_render_through_top_up: bool) -> f32 {
        const TICKS: usize = 800; // 8 s: the canceller needs a while to adapt
        const MEASURED_TICKS: usize = 100;
        const ROOM_DELAY_FRAMES: usize = 5; // 50 ms from ring to mic
        const ECHO_GAIN: f32 = 0.5;
        let energy = |frame: &[f32]| frame.iter().map(|s| s * s).sum::<f32>();

        let mut apm = audio_processing(Config {
            echo_canceller: Some(EchoCanceller::default()),
            ..Default::default()
        });
        apm.set_stream_delay_ms(50).unwrap();

        let mut seed = 12345u32;
        let mut far_end = move || {
            Ok(Some(std::array::from_fn::<i16, SPEAKER_FRAME_SAMPLES, _>(
                |_| {
                    seed = seed.wrapping_mul(1_664_525).wrapping_add(1_013_904_223);
                    ((seed >> 16) as i16) / 8 // white noise, about 12% of full scale
                },
            )))
        };

        let (mut producer, mut consumer) = ring(4800);
        let mut room = std::collections::VecDeque::from(vec![
            [0.0f32; SPEAKER_FRAME_SAMPLES];
            ROOM_DELAY_FRAMES
        ]);
        let (mut echo, mut left) = (0.0, 0.0);
        for tick in 0..TICKS {
            if feed_render_through_top_up {
                top_up_output(
                    &mut producer,
                    SPEAKER_FRAME_SAMPLES,
                    &mut far_end,
                    &std::sync::Mutex::default(),
                    &mut apm,
                )
                .unwrap();
            } else {
                let frame: Frame = far_end().unwrap().unwrap();
                producer.push_slice(&frame);
            }

            // The sound card plays one frame...
            let mut played = [0i16; SPEAKER_FRAME_SAMPLES];
            consumer.pop_slice(&mut played);
            // ...which reaches the mic a little later and quieter.
            room.push_back(played.map(|s| s as f32 / i16::MAX as f32 * ECHO_GAIN));
            let mic = room.pop_front().unwrap();

            let mut processed = [0.0f32; SPEAKER_FRAME_SAMPLES];
            apm.process_capture_f32(&[&mic], &mut [&mut processed])
                .unwrap();
            if tick >= TICKS - MEASURED_TICKS {
                echo += energy(&mic);
                left += energy(&processed);
            }
        }
        left / echo
    }

    #[test]
    fn the_echo_canceller_removes_what_the_speakers_played() {
        let remaining = echo_remaining(true);
        eprintln!("echo remaining with the render reference: {remaining}");
        assert!(
            remaining < 0.01,
            "{remaining} of the echo is still in the mic"
        );
    }

    #[test]
    fn without_the_render_reference_the_echo_stays() {
        // Guards the test above: it only means something if cancelling needs the reference.
        let remaining = echo_remaining(false);
        eprintln!("echo remaining without the render reference: {remaining}");
        assert!(
            remaining > 0.2,
            "the echo went away without a reference: {remaining}"
        );
    }
}
