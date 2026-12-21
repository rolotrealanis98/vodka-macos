//! Compare immutable event snapshots in whole macro-tile rows. Units are
//! element rows, so compressed textures never split a compression block.
use super::{Dimension, Error, Layout};
use std::ops::Range;

pub struct Snapshot {
    prefix: blake3::Hash,
    bands: Vec<blake3::Hash>,
    rows: u32,
    height: u32,
}

impl Snapshot {
    /// Only compare snapshots belonging to the same host texture and layout.
    /// Lower mips (including the shared tail) form one indivisible prefix.
    pub fn capture(layout: &Layout, bytes: &[u8]) -> Option<Self> {
        let d = &layout.desc;
        let m = layout.mips.first()?;
        if d.dimension != Dimension::Tex2d || layout.slices != 1 || layout.thick
            || d.samples != 1 || m.tail.is_some() || !layout.addressable() || d.swizzle.xor()
        {
            return None;
        }
        let pitch = u64::from(m.pitch) * u64::from(d.element_bytes);
        let step = layout.block[1];
        // Amortize the hash and copy commands over at least 64 KiB.
        let rows = u32::try_from(65536u64.div_ceil(pitch)).ok()?.next_multiple_of(step);
        if m.height.div_ceil(rows) < 4 {
            return None;
        }
        let (prefix, top) = bytes.get(..layout.size as usize)?.split_at_checked(m.offset as usize)?;
        let top = top.get(..(pitch * u64::from(m.rows)) as usize)?;
        let bands = top.chunks((pitch * u64::from(rows)) as usize)
            .take(m.height.div_ceil(rows) as usize).map(blake3::hash).collect();
        Some(Self { prefix: blake3::hash(prefix), bands, rows, height: m.height })
    }

    /// None means upload the whole texture. An empty list is an exact repeat.
    pub fn changed(&self, old: &Self) -> Option<Vec<Range<u32>>> {
        if self.prefix != old.prefix || self.rows != old.rows || self.height != old.height
            || self.bands.len() != old.bands.len()
        {
            return None;
        }
        let mut ranges: Vec<Range<u32>> = Vec::new();
        let mut dirty = 0;
        for (i, (a, b)) in self.bands.iter().zip(&old.bands).enumerate() {
            if a == b {
                continue;
            }
            dirty += 1;
            if dirty * 2 > self.bands.len() {
                return None;
            }
            let start = i as u32 * self.rows;
            let end = (start + self.rows).min(self.height);
            if let Some(last) = ranges.last_mut() && last.end == start {
                last.end = end;
            } else if ranges.len() < 8 {
                ranges.push(start..end);
            } else {
                return None;
            }
        }
        Some(ranges)
    }
}

impl Layout {
    /// Detile a compact mip-zero row range using the normal walker, including
    /// its ARM64EC fast path. Whole macro-tile rows are contiguous in memory.
    pub fn detile_band(&self, tiled: &[u8], rows: Range<u32>, out: &mut [u8], pitch: usize) -> Result<(), Error> {
        let m = self.mips.first().ok_or(Error::Invalid)?;
        if self.desc.dimension != Dimension::Tex2d || self.slices != 1 || self.thick
            || self.desc.samples != 1 || m.tail.is_some() || self.desc.swizzle.xor()
            || rows.is_empty() || rows.end > m.height || !rows.start.is_multiple_of(self.block[1])
        {
            return Err(Error::Invalid);
        }
        let mut view = self.clone();
        view.mips[0].offset += u64::from(rows.start) * u64::from(m.pitch) * u64::from(self.desc.element_bytes);
        view.mips[0].height = rows.end - rows.start;
        view.detile(tiled, 0, 0, out, pitch, 0)
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::texture::{Desc, Swizzle};

    #[test]
    fn sparse_updates_reconstruct_full_detile_including_last_partial_row() {
        for (swizzle, block, element_bytes) in [
            (Swizzle::LINEAR, 1, 4), (Swizzle::SW_64KB_S, 1, 4), (Swizzle::SW_4KB_D, 4, 16),
        ] {
            let layout = Layout::new(&Desc {
                dimension: Dimension::Tex2d, width: 513 * block, height: 1025 * block,
                depth: 1, mips: 4, element_bytes, block, samples: 1, swizzle,
            }).unwrap();
            let mut bytes = vec![0; layout.size as usize];
            let old = Snapshot::capture(&layout, &bytes).unwrap();
            assert!(old.changed(&old).unwrap().is_empty());
            for y in [0, old.rows, 1024] {
                bytes[layout.offset(0, 512, y, 0).unwrap() as usize] = 99;
            }
            let now = Snapshot::capture(&layout, &bytes).unwrap();
            let changes = now.changed(&old).unwrap();
            assert_eq!(changes.len(), 2);
            let pitch = 513 * element_bytes as usize + 11;
            let mut full = vec![0; pitch * 1025];
            let mut patched = full.clone();
            layout.detile(&bytes, 0, 0, &mut full, pitch, 0).unwrap();
            for r in changes {
                let dst = &mut patched[r.start as usize * pitch..r.end as usize * pitch];
                layout.detile_band(&bytes, r, dst, pitch).unwrap();
            }
            assert!(patched == full);
            bytes[layout.offset(1, 0, 0, 0).unwrap() as usize] ^= 1;
            assert!(Snapshot::capture(&layout, &bytes).unwrap().changed(&now).is_none());
            bytes.fill(1);
            assert!(Snapshot::capture(&layout, &bytes).unwrap().changed(&old).is_none());
        }
    }
}
