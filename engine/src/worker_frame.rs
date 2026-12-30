//! Private guard/holder requests. The desktop PTY protocol is independent.
use serde_json::{Value, json};
use std::io::{self, Read, Write};

pub const FRAME_MARKER: u16 = 0xffff;
pub const EXTENDED_MARKER: u16 = 0xfffe;
pub const EXTENDED_ENV: &str = "NEKYIA_WORKER_COMPACT_FRAMES";
pub const EXTENDED_READY: u8 = b'C';
// Only a guard that negotiated WATCH_READY may send these private messages.
pub const WATCH_ENV: &str = "NEKYIA_WORKER_WATCH";
pub const WATCH_READY: u8 = b'W';
pub const WATCH: u16 = 0xfffd;
pub const UNWATCH: u16 = 0xfffc;
pub const MAX_FRAME: usize = 48 * 1024;
pub const MAX_EVENTS: usize = 32;
pub const MAX_ROWS: u16 = 512;

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct Region {
    start: u16,
    count: u16,
}

impl Region {
    fn new(start: u16, count: u16) -> Option<Self> {
        (start < MAX_ROWS && (1..=MAX_ROWS).contains(&count)).then_some(Self { start, count })
    }

    pub fn bounds(self, rows: usize) -> std::ops::Range<usize> {
        let start = usize::from(self.start).min(rows);
        start..(start + usize::from(self.count)).min(rows)
    }

    pub fn clipped(self, rows: usize) -> Value {
        let bounds = self.bounds(rows);
        json!({"start":bounds.start, "count":bounds.len(), "clipped":bounds.len() != usize::from(self.count)})
    }
}

#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub struct FrameRequest {
    pub since: u64,
    pub region: Option<Region>,
    pub events_since: Option<u64>,
}

impl From<u64> for FrameRequest {
    fn from(since: u64) -> Self {
        Self {
            since,
            ..Self::default()
        }
    }
}

impl FrameRequest {
    pub fn extended(self) -> bool {
        self.region.is_some() || self.events_since.is_some()
    }

    pub fn options(since: u64, args: &Value) -> Result<Self, &'static str> {
        let region = if let Some(r) = args.get("region") {
            let field = |name: &str| u16::try_from(r.get(name)?.as_u64()?).ok();
            let region = r
                .as_object()
                .filter(|o| o.len() == 2)
                .and_then(|_| Region::new(field("start")?, field("count")?));
            Some(region.ok_or("region requires start 0..511 and count 1..512")?)
        } else {
            None
        };
        let events_since = args
            .get("events_since")
            .map(|v| v.as_u64().ok_or("invalid events_since cursor"))
            .transpose()?;
        Ok(Self {
            since,
            region,
            events_since,
        })
    }

    pub fn guard_message(self) -> Value {
        let mut msg = json!({"frame":self.since});
        if let Some(r) = self.region {
            msg["region"] = json!({"start":r.start,"count":r.count});
        }
        if let Some(after) = self.events_since {
            msg["events_since"] = json!(after);
        }
        msg
    }

    pub fn write_to(self, mut out: impl Write) -> io::Result<()> {
        // Preserve the original ten-byte request for every ordinary read.
        let mut bytes = [0; 23];
        bytes[2..10].copy_from_slice(&self.since.to_be_bytes());
        if !self.extended() {
            bytes[..2].copy_from_slice(&FRAME_MARKER.to_be_bytes());
            return out.write_all(&bytes[..10]);
        }
        // Big-endian suffix: u16 start, u16 count (0/0 = full view),
        // u8 event cursor present, u64 cursor (zero is a valid cursor).
        bytes[..2].copy_from_slice(&EXTENDED_MARKER.to_be_bytes());
        if let Some(r) = self.region {
            bytes[10..12].copy_from_slice(&r.start.to_be_bytes());
            bytes[12..14].copy_from_slice(&r.count.to_be_bytes());
        }
        if let Some(after) = self.events_since {
            bytes[14] = 1;
            bytes[15..].copy_from_slice(&after.to_be_bytes());
        }
        out.write_all(&bytes)
    }

    pub fn read_from(marker: u16, mut input: impl Read) -> io::Result<Self> {
        let mut body = [0; 21];
        let len = match marker {
            FRAME_MARKER => 8,
            EXTENDED_MARKER => body.len(),
            _ => return Err(io::ErrorKind::InvalidData.into()),
        };
        input.read_exact(&mut body[..len])?;
        let mut request = Self::from(u64::from_be_bytes(body[..8].try_into().unwrap()));
        if marker == EXTENDED_MARKER {
            let extra = &body[8..];
            let start = u16::from_be_bytes([extra[0], extra[1]]);
            let count = u16::from_be_bytes([extra[2], extra[3]]);
            if (start, count) != (0, 0) {
                request.region = Some(Region::new(start, count).ok_or(io::ErrorKind::InvalidData)?);
            }
            let after = u64::from_be_bytes(extra[5..].try_into().unwrap());
            request.events_since = match extra[4] {
                1 => Some(after),
                0 if after == 0 && request.region.is_some() => None,
                _ => return Err(io::ErrorKind::InvalidData.into()),
            };
        }
        Ok(request)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn optional_fields_round_trip_without_reserving_either_cursor_value() {
        for options in [
            json!({}),
            json!({"events_since":0}),
            json!({"region":{"start":511,"count":512}}),
            json!({"region":{"start":0,"count":1},"events_since":u64::MAX}),
        ] {
            let request = FrameRequest::options(u64::MAX, &options).unwrap();
            let mut bytes = Vec::new();
            request.write_to(&mut bytes).unwrap();
            let marker = u16::from_be_bytes([bytes[0], bytes[1]]);
            assert_eq!(bytes.len(), if request.extended() { 23 } else { 10 });
            assert_eq!(
                FrameRequest::read_from(marker, &bytes[2..]).unwrap(),
                request
            );
            assert!(FrameRequest::read_from(marker, &bytes[2..bytes.len() - 1]).is_err());
        }
    }
}
