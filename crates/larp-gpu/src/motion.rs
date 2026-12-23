//! Offline, process-local controller route. Start after sustained world draws.
use std::sync::{OnceLock, atomic::{AtomicUsize, Ordering}};
use std::time::Instant;

static STEP: AtomicUsize = AtomicUsize::new(0);

fn mode() -> &'static str {
    static MODE: OnceLock<String> = OnceLock::new();
    MODE.get_or_init(|| std::env::var("LARP_MACOS_MOTION").unwrap_or_default())
}

pub fn enabled() -> bool {
    matches!(mode(), "control" | "candidate") && larp_core::host::on_crossarch()
}

pub(crate) fn reuse() -> bool {
    crate::perf_flags::macos_streaming() && mode() != "control"
}

// End time in ms after world entry, phase, forward, yaw, pitch.
const ROUTE: &[(u64, &str, f32, f32, f32)] = &[
    (15000, "warm", 0., 0., 0.),
    (21000, "still", 0., 0., 0.),
    (27000, "pan-left", 0., -1., 0.),
    (28000, "pause", 0., 0., 0.),
    (29500, "up", 0., 0., 0.4),
    (30000, "pause", 0., 0., 0.),
    (31500, "down", 0., 0., -0.4),
    (33000, "pause", 0., 0., 0.),
    (39000, "pan-right", 0., 1., 0.),
    (40000, "pause", 0., 0., 0.),
    (52000, "walk-in", 1., 0., 0.),
    (54000, "turn", 0., 1., 0.),
    (64000, "walk-through", 1., 0., 0.),
    (70000, "settle", 0., 0., 0.),
];

pub fn controls() -> (f32, f32, f32, f32, f32) {
    static PROFILE: OnceLock<String> = OnceLock::new();
    let profile = PROFILE.get_or_init(|| std::env::var("LARP_MACOS_ROUTE").unwrap_or_default());
    let (_, phase, forward, yaw, pitch) = ROUTE[STEP.load(Ordering::Relaxed)];
    // City starts in a vehicle. Night/rain use the normal walking route
    // from scene-specific saves; water stays on the original shoreline.
    match profile.as_str() {
        "city" => (0., yaw * 0.35, pitch, forward * 0.55, if phase == "settle" { 1. } else { 0. }),
        "water" => (0., yaw, pitch, 0., 0.),
        _ => (forward, yaw, pitch, 0., 0.),
    }
}

#[derive(Default)]
pub(crate) struct Run {
    world: Option<Instant>,
    consecutive: u32,
    times: Vec<u32>,
    draws: u64,
    finished: bool,
}

impl Run {
    pub(crate) fn frame(&mut self, now: Instant, us: u32, draws: u64) -> bool {
        if self.finished {
            return false;
        }
        let Some(start) = self.world else {
            self.consecutive = if draws >= 2500 { self.consecutive + 1 } else { 0 };
            // Loading can already draw the whole scene for several seconds.
            // Anchor the warm-up to free camera control, not the loading fade.
            if self.consecutive >= 30 && !crate::framewarp::look_locked() {
                self.world = Some(now);
                crate::mips::take_reuse_counts();
                crate::texevents::report_motion();
                tracing::info!("motion: world detected");
            }
            return false;
        };
        self.times.push(us);
        self.draws += draws;
        let i = STEP.load(Ordering::Relaxed);
        let (end, phase, ..) = ROUTE[i];
        let elapsed = now.duration_since(start).as_millis() as u64;
        if elapsed < end {
            return false;
        }
        self.times.sort_unstable();
        crate::texevents::report_motion();
        let n = self.times.len();
        let total_us: u64 = self.times.iter().copied().map(u64::from).sum();
        let percentile = |p: usize| self.times[(n * p).div_ceil(100) - 1];
        let [kept_hits, shown_hits, misses, retained, evicted] = crate::mips::take_reuse_counts();
        tracing::info!(phase, elapsed, frames = n, total_us, draws = self.draws,
            kept_bytes = crate::mips::kept_bytes(), kept_hits, shown_hits, misses, retained, evicted,
            within_60 = self.times.partition_point(|&v| v <= 16_667),
            within_50 = self.times.partition_point(|&v| v <= 20_000),
            within_30 = self.times.partition_point(|&v| v <= 33_333),
            p50_us = percentile(50), p95_us = percentile(95), p99_us = percentile(99),
            over_100ms = self.times.iter().filter(|&&v| v > 100000).count(), "motion: segment");
        self.times.clear();
        self.draws = 0;
        if i + 1 == ROUTE.len() || elapsed >= ROUTE[i + 1].0 {
            self.finished = true;
            STEP.store(0, Ordering::Relaxed);
            if i + 1 == ROUTE.len() {
                tracing::info!("motion: complete");
            } else {
                tracing::warn!("motion: missed phase, invalid run");
            }
            return true;
        }
        STEP.store(i + 1, Ordering::Relaxed);
        false
    }
}
