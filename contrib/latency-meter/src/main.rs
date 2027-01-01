//! Measures how late a real device's voice is heard on this computer. See the README.

use std::{
    error::Error,
    sync::{Arc, Mutex},
    thread,
    time::Duration,
};

use cpal::{
    SampleFormat, StreamConfig, SupportedStreamConfigRange,
    traits::{DeviceTrait, HostTrait, StreamTrait},
};
use mumbo_core::latency::{
    MARKER_AT_MS, MARKER_MS, PHRASE_PERIOD_MS, SAMPLE_RATE, find_marker, speech,
};

const PHRASES: usize = 6;

/// How long the devices may take to start.
const STARTUP_MS: usize = 1000;

fn main() -> Result<(), Box<dyn Error>> {
    let host = cpal::default_host();
    let args: Vec<String> = std::env::args().skip(1).collect();
    let (input_name, channel) = match args.iter().map(String::as_str).collect::<Vec<_>>()[..] {
        ["--list"] => {
            for device in host.input_devices()? {
                match config(device.supported_input_configs()?) {
                    Ok(config) => println!("{} ({} channels)", device.description()?.name(), config.channels),
                    Err(e) => println!("{} (unusable: {e})", device.description()?.name()),
                }
            }
            return Ok(());
        }
        [name, channel] => (name, channel.parse::<usize>()?),
        _ => return Err("usage: latency-meter --list | <input device> <channel, from 1>".into()),
    };

    let input = host
        .input_devices()?
        .find(|device| device.description().is_ok_and(|d| d.name() == input_name))
        .ok_or("no such input; try --list")?;
    let input_config = config(input.supported_input_configs()?)?;
    let input_channels = input_config.channels as usize;
    if !(1..=input_channels).contains(&channel) {
        return Err(format!("{input_name} has channels 1 to {input_channels}").into());
    }
    let output = host.default_output_device().ok_or("no output device")?;
    let output_config = config(output.supported_output_configs()?)?;
    let output_channels = output_config.channels as usize;

    let recording = Arc::new(Mutex::new(Vec::new()));
    let recorded = recording.clone();
    let recorder = input.build_input_stream(
        input_config,
        move |samples: &[f32], _| {
            let channel = samples.chunks(input_channels).map(|frame| frame[channel - 1]);
            recorded.lock().unwrap().extend(channel);
        },
        |e| eprintln!("recording failed: {e}"),
        None,
    )?;
    let mut to_say = speech(PHRASES).into_iter();
    let speaker = output.build_output_stream(
        output_config,
        move |samples: &mut [f32], _| {
            for frame in samples.chunks_mut(output_channels) {
                frame.fill(to_say.next().unwrap_or(0.0));
            }
        },
        |e| eprintln!("playing failed: {e}"),
        None,
    )?;

    let total_ms = PHRASES * PHRASE_PERIOD_MS + STARTUP_MS;
    println!("Playing {PHRASES} phrases on {}...", output.description()?.name());
    recorder.play()?;
    speaker.play()?;
    thread::sleep(Duration::from_millis(total_ms as u64));
    drop((speaker, recorder));

    let latencies = latencies(&recording.lock().unwrap(), PHRASES)
        .ok_or("Didn't record what we played. Is this the right input and channel?")?;
    for (n, latency) in latencies.iter().enumerate() {
        match latency {
            Some(ms) => println!("Phrase {}: {ms:.0} ms", n + 1),
            None => println!("Phrase {}: not heard", n + 1),
        }
    }
    Ok(())
}

/// The measurer only works at its own sample rate.
fn config(
    supported: impl Iterator<Item = SupportedStreamConfigRange>,
) -> Result<StreamConfig, Box<dyn Error>> {
    Ok(supported
        .filter(|c| c.sample_format() == SampleFormat::F32)
        .find_map(|c| c.try_with_sample_rate(SAMPLE_RATE as u32))
        .ok_or("it doesn't support 48 kHz")?
        .config())
}

/// How long after each phrase its first copy was heard, in ms. `None` if we
/// didn't even record the phrases themselves.
fn latencies(recording: &[f32], phrases: usize) -> Option<Vec<Option<f32>>> {
    // A copy can match as well as the original does, but it always comes later.
    let mut first = find_marker(recording, 0..MARKER_AT_MS + STARTUP_MS)?;
    while let Some(earlier) = find_marker(recording, 0..(first as usize).saturating_sub(MARKER_MS)) {
        first = earlier;
    }
    let latencies = (0..phrases).map(|phrase| {
        let said = first as usize + phrase * PHRASE_PERIOD_MS;
        let copies = said + MARKER_MS + 10..said + PHRASE_PERIOD_MS - MARKER_MS;
        find_marker(recording, copies).map(|heard| heard - (first + (phrase * PHRASE_PERIOD_MS) as f32))
    });
    Some(latencies.collect())
}

#[cfg(test)]
mod tests {
    use super::*;

    /// `speech` starting `offset_ms` in, plus a quieter copy `delay_ms` later.
    fn recording(offset_ms: usize, delay_ms: Option<usize>) -> Vec<f32> {
        let speech = speech(3);
        let mut recording = vec![0.0; speech.len() + SAMPLE_RATE];
        let mut add = |at_ms: usize, volume: f32| {
            let rest = &mut recording[at_ms * SAMPLE_RATE / 1000..];
            for (out, sample) in rest.iter_mut().zip(&speech) {
                *out += sample * volume;
            }
        };
        add(offset_ms, 0.8);
        if let Some(delay_ms) = delay_ms {
            add(offset_ms + delay_ms, 0.2);
        }
        recording
    }

    #[test]
    fn measures_the_time_between_a_phrase_and_its_copy() {
        for delay_ms in [80, 300, 900, 1500] {
            let latencies = latencies(&recording(137, Some(delay_ms)), 3).unwrap();
            for latency in latencies {
                let latency = latency.expect("not heard");
                assert!((latency - delay_ms as f32).abs() < 2.0, "{latency} ms, not {delay_ms}");
            }
        }
    }

    #[test]
    fn a_missing_copy_is_not_heard() {
        assert_eq!(latencies(&recording(137, None), 3), Some(vec![None; 3]));
    }

    #[test]
    fn silence_is_not_a_recording_of_us() {
        assert_eq!(latencies(&[0.0; 5 * SAMPLE_RATE], 1), None);
    }
}
