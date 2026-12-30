//! The frame reader on a stream of stranger bytes, as either side reads it. The first byte picks the side and how
//! many bytes a read hands over at most.
#![no_main]

use std::sync::Mutex;

use libfuzzer_sys::fuzz_target;
use twidget_stream::{FrameReader, MAX_FRAME_BYTES, Side, Stream};

struct Bytes<'a> {
    rest: Mutex<&'a [u8]>,
    chunk: usize,
}

impl Stream for Bytes<'_> {
    fn read(&self, out: &mut [u8]) -> usize {
        let Ok(mut rest) = self.rest.lock() else { return 0 };
        let n = out.len().min(rest.len()).min(self.chunk);
        let (head, tail) = rest.split_at(n);
        out[..n].copy_from_slice(head);
        *rest = tail;
        n
    }
    fn write(&self, _bytes: &[u8]) -> bool {
        true
    }
    fn shutdown(&self) {}
}

fuzz_target!(|data: &[u8]| {
    let Some((&first, bytes)) = data.split_first() else { return };
    let side = if first & 1 == 0 { Side::Host } else { Side::Engine };
    let stream = Bytes { rest: Mutex::new(bytes), chunk: usize::from(first >> 1).max(1) };
    let mut reader = FrameReader::new(&stream, side);
    while let Ok(Some(frame)) = reader.next(MAX_FRAME_BYTES) {
        std::hint::black_box(&frame.str);
    }
});
