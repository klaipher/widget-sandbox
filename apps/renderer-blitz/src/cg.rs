//! `anyrender` backend on CoreGraphics + CoreText (Apple platforms only): the same
//! blitz-paint scene that `vello_cpu` rasterises, drawn by the platform instead.
//! Glyphs go through `CTFontDrawGlyphs` from the very font file parley shaped
//! with, so text antialiasing, hinting and colour emoji are the system's own;
//! fills, strokes, gradients, images and clips go to the CGContext over the
//! caller's RGBA buffer. Layout, cascade and shaping stay in Rust — only the
//! pixels change hands (docs/blitz-experiment.md, "PaintScene on CoreGraphics").
//!
//! Selected with `TWB_BACKEND=cg` or `twb_set_backend(handle, "cg")`. Raw FFI,
//! no new crates. Known gaps: `Extend::Repeat`/`Reflect` gradients draw once,
//! sweep gradients are 96 flat wedges, CSS filters are ignored, gradient text
//! takes its first stop colour.

#![allow(non_upper_case_globals, non_snake_case, clippy::too_many_arguments)]
// Handles are `Ref`/`Owned`: always live, released by drop. A declaration is `safe` where that and its value arguments
// are all the call needs.

use anyrender::{Filter, Glyph, ImageRenderer, NormalizedCoord, Paint, PaintRef, PaintScene, RenderContext};
use kurbo::{Affine, Cap, Join, PathEl, Point, Rect, RoundedRect, Shape, Stroke};
use peniko::color::Srgb;
use peniko::{BlendMode, Color, ColorStops, Compose, Extend, Fill, FontData, Gradient, GradientKind, ImageAlphaType, ImageBrushRef, ImageData, ImageFormat, ImageQuality, Mix, StyleRef};
use skrifa::MetadataProvider;
use std::collections::HashMap;
use std::ffi::{c_char, c_void};
use std::marker::PhantomData;
use std::ptr::{null, NonNull};
use std::sync::{Arc, Mutex, OnceLock};

const TOLERANCE: f64 = 0.1;

// ───────────────────────── FFI ─────────────────────────

/// A live CoreFoundation-family object (CG, CT and CF types alike), borrowed from the [`Owned`] that releases it.
/// The kind parameter keeps a path from being passed where a context goes.
#[repr(transparent)]
struct Ref<'a, K>(NonNull<c_void>, PhantomData<(&'a (), fn() -> K)>);
impl<K> Clone for Ref<'_, K> {
    fn clone(&self) -> Self {
        *self
    }
}
impl<K> Copy for Ref<'_, K> {}
impl<'a, K> Ref<'a, K> {
    /// The same object as a member of a collection.
    fn any(self) -> Ref<'a, Any> {
        Ref(self.0, PhantomData)
    }
}

/// One reference to such an object, released on drop. `Option<Owned<K>>` is what a "Create" function returns.
#[repr(transparent)]
struct Owned<K>(NonNull<c_void>, PhantomData<fn() -> K>);
impl<K> Owned<K> {
    fn get(&self) -> Ref<'_, K> {
        Ref(self.0, PhantomData)
    }
    fn retained(&self) -> Owned<K> {
        // SAFETY: a live object (this value holds a reference); the new one belongs to the value returned.
        Owned(unsafe { CFRetain(self.0) }, PhantomData)
    }
}
impl<K> Drop for Owned<K> {
    fn drop(&mut self) {
        // SAFETY: the one reference this value holds, given up once.
        unsafe { CFRelease(self.0) };
    }
}

macro_rules! kinds {
    ($($k:ident),*) => { $(enum $k {})* };
}
kinds!(Any, Data, Str, Array, Dictionary, Number, Context, Path, ColorSpace, CgGradient, Image, Provider, Font, Descriptor);
type CFIndex = isize;
type CGGlyph = u16;

#[repr(C)]
#[derive(Clone, Copy)]
struct CGPoint {
    x: f64,
    y: f64,
}
#[repr(C)]
#[derive(Clone, Copy)]
struct CGSize {
    width: f64,
    height: f64,
}
#[repr(C)]
#[derive(Clone, Copy)]
struct CGRect {
    origin: CGPoint,
    size: CGSize,
}
#[repr(C)]
#[derive(Clone, Copy)]
struct CGAffineTransform {
    a: f64,
    b: f64,
    c: f64,
    d: f64,
    tx: f64,
    ty: f64,
}

const kCFStringEncodingUTF8: u32 = 0x0800_0100;
const kCFNumberSInt32Type: CFIndex = 3;
const kCFNumberDoubleType: CFIndex = 13;
const kCGImageAlphaPremultipliedLast: u32 = 1;
const kCGImageAlphaPremultipliedFirst: u32 = 2;
const kCGImageAlphaLast: u32 = 3;
const kCGImageAlphaFirst: u32 = 4;
const kCGBitmapByteOrder32Little: u32 = 2 << 12;
const kCGBitmapByteOrder32Big: u32 = 4 << 12;
const kCGGradientDrawsBeforeStartLocation: u32 = 1;
const kCGGradientDrawsAfterEndLocation: u32 = 2;
const kCGTextFill: i32 = 0;
const kCGTextStroke: i32 = 1;
const kCGRenderingIntentDefault: i32 = 0;

#[link(name = "CoreFoundation", kind = "framework")]
unsafe extern "C" {
    static kCFTypeDictionaryKeyCallBacks: c_void;
    static kCFTypeDictionaryValueCallBacks: c_void;
    fn CFRelease(cf: NonNull<c_void>);
    fn CFRetain(cf: NonNull<c_void>) -> NonNull<c_void>;
    fn CFDataCreate(allocator: *const c_void, bytes: *const u8, length: CFIndex) -> Option<Owned<Data>>;
    fn CFStringGetCString(s: Ref<'_, Str>, buffer: *mut c_char, size: CFIndex, encoding: u32) -> u8;
    safe fn CFArrayGetCount(array: Ref<'_, Array>) -> CFIndex;
    fn CFArrayGetValueAtIndex<'a>(array: Ref<'a, Array>, idx: CFIndex) -> Ref<'a, Descriptor>;
    fn CFDictionaryCreate(
        allocator: *const c_void,
        keys: *const Ref<'_, Any>,
        values: *const Ref<'_, Any>,
        count: CFIndex,
        key_callbacks: *const c_void,
        value_callbacks: *const c_void,
    ) -> Option<Owned<Dictionary>>;
    fn CFNumberCreate(allocator: *const c_void, the_type: CFIndex, value: *const c_void) -> Option<Owned<Number>>;
}

#[link(name = "CoreGraphics", kind = "framework")]
unsafe extern "C" {
    safe fn CGColorSpaceCreateDeviceRGB() -> Option<Owned<ColorSpace>>;
    fn CGBitmapContextCreate(
        data: *mut c_void,
        width: usize,
        height: usize,
        bits_per_component: usize,
        bytes_per_row: usize,
        space: Ref<'_, ColorSpace>,
        bitmap_info: u32,
    ) -> Option<Owned<Context>>;
    safe fn CGContextSaveGState(c: Ref<'_, Context>);
    safe fn CGContextRestoreGState(c: Ref<'_, Context>);
    safe fn CGContextConcatCTM(c: Ref<'_, Context>, t: CGAffineTransform);
    safe fn CGContextTranslateCTM(c: Ref<'_, Context>, tx: f64, ty: f64);
    safe fn CGContextScaleCTM(c: Ref<'_, Context>, sx: f64, sy: f64);
    safe fn CGContextSetRGBFillColor(c: Ref<'_, Context>, r: f64, g: f64, b: f64, a: f64);
    safe fn CGContextSetRGBStrokeColor(c: Ref<'_, Context>, r: f64, g: f64, b: f64, a: f64);
    safe fn CGContextBeginPath(c: Ref<'_, Context>);
    safe fn CGContextAddPath(c: Ref<'_, Context>, path: Ref<'_, Path>);
    safe fn CGContextFillPath(c: Ref<'_, Context>);
    safe fn CGContextEOFillPath(c: Ref<'_, Context>);
    safe fn CGContextStrokePath(c: Ref<'_, Context>);
    safe fn CGContextClip(c: Ref<'_, Context>);
    safe fn CGContextEOClip(c: Ref<'_, Context>);
    safe fn CGContextReplacePathWithStrokedPath(c: Ref<'_, Context>);
    safe fn CGContextSetLineWidth(c: Ref<'_, Context>, width: f64);
    safe fn CGContextSetLineJoin(c: Ref<'_, Context>, join: i32);
    safe fn CGContextSetLineCap(c: Ref<'_, Context>, cap: i32);
    safe fn CGContextSetMiterLimit(c: Ref<'_, Context>, limit: f64);
    fn CGContextSetLineDash(c: Ref<'_, Context>, phase: f64, lengths: *const f64, count: usize);
    safe fn CGContextSetAlpha(c: Ref<'_, Context>, alpha: f64);
    safe fn CGContextSetBlendMode(c: Ref<'_, Context>, mode: i32);
    safe fn CGContextBeginTransparencyLayer(c: Ref<'_, Context>, aux: Option<Ref<'_, Dictionary>>);
    safe fn CGContextEndTransparencyLayer(c: Ref<'_, Context>);
    safe fn CGContextSetShouldAntialias(c: Ref<'_, Context>, b: bool);
    safe fn CGContextSetAllowsAntialiasing(c: Ref<'_, Context>, b: bool);
    safe fn CGContextSetShouldSmoothFonts(c: Ref<'_, Context>, b: bool);
    safe fn CGContextSetAllowsFontSmoothing(c: Ref<'_, Context>, b: bool);
    safe fn CGContextSetShouldSubpixelPositionFonts(c: Ref<'_, Context>, b: bool);
    safe fn CGContextSetAllowsFontSubpixelPositioning(c: Ref<'_, Context>, b: bool);
    safe fn CGContextSetShouldSubpixelQuantizeFonts(c: Ref<'_, Context>, b: bool);
    safe fn CGContextSetAllowsFontSubpixelQuantization(c: Ref<'_, Context>, b: bool);
    safe fn CGContextSetTextMatrix(c: Ref<'_, Context>, t: CGAffineTransform);
    safe fn CGContextSetTextDrawingMode(c: Ref<'_, Context>, mode: i32);
    safe fn CGContextSetInterpolationQuality(c: Ref<'_, Context>, quality: i32);
    safe fn CGContextDrawLinearGradient(c: Ref<'_, Context>, g: Ref<'_, CgGradient>, start: CGPoint, end: CGPoint, options: u32);
    safe fn CGContextDrawRadialGradient(
        c: Ref<'_, Context>,
        g: Ref<'_, CgGradient>,
        start_center: CGPoint,
        start_radius: f64,
        end_center: CGPoint,
        end_radius: f64,
        options: u32,
    );
    fn CGGradientCreateWithColorComponents(space: Ref<'_, ColorSpace>, components: *const f64, locations: *const f64, count: usize) -> Option<Owned<CgGradient>>;
    safe fn CGContextDrawImage(c: Ref<'_, Context>, rect: CGRect, image: Ref<'_, Image>);
    safe fn CGContextDrawTiledImage(c: Ref<'_, Context>, rect: CGRect, image: Ref<'_, Image>);
    fn CGImageCreate(
        width: usize,
        height: usize,
        bits_per_component: usize,
        bits_per_pixel: usize,
        bytes_per_row: usize,
        space: Ref<'_, ColorSpace>,
        bitmap_info: u32,
        provider: Ref<'_, Provider>,
        decode: *const f64,
        should_interpolate: bool,
        intent: i32,
    ) -> Option<Owned<Image>>;
    safe fn CGDataProviderCreateWithCFData(data: Ref<'_, Data>) -> Option<Owned<Provider>>;
    safe fn CGPathCreateMutable() -> Option<Owned<Path>>;
    safe fn CGPathMoveToPoint(path: Ref<'_, Path>, m: Option<&CGAffineTransform>, x: f64, y: f64);
    safe fn CGPathAddLineToPoint(path: Ref<'_, Path>, m: Option<&CGAffineTransform>, x: f64, y: f64);
    safe fn CGPathAddQuadCurveToPoint(path: Ref<'_, Path>, m: Option<&CGAffineTransform>, cpx: f64, cpy: f64, x: f64, y: f64);
    safe fn CGPathAddCurveToPoint(path: Ref<'_, Path>, m: Option<&CGAffineTransform>, c1x: f64, c1y: f64, c2x: f64, c2y: f64, x: f64, y: f64);
    safe fn CGPathCloseSubpath(path: Ref<'_, Path>);
    safe fn CGPathGetBoundingBox(path: Ref<'_, Path>) -> CGRect;
}

#[link(name = "CoreText", kind = "framework")]
unsafe extern "C" {
    // set before any code runs
    safe static kCTFontVariationAttribute: Ref<'static, Str>;
    safe fn CTFontCreateWithFontDescriptor(descriptor: Ref<'_, Descriptor>, size: f64, matrix: Option<&CGAffineTransform>) -> Option<Owned<Font>>;
    safe fn CTFontCreateCopyWithAttributes(font: Ref<'_, Font>, size: f64, matrix: Option<&CGAffineTransform>, attributes: Option<Ref<'_, Descriptor>>) -> Option<Owned<Font>>;
    fn CTFontDrawGlyphs(font: Ref<'_, Font>, glyphs: *const CGGlyph, positions: *const CGPoint, count: usize, context: Ref<'_, Context>);
    safe fn CTFontCopyPostScriptName(font: Ref<'_, Font>) -> Option<Owned<Str>>;
    safe fn CTFontDescriptorCreateWithAttributes(attributes: Ref<'_, Dictionary>) -> Option<Owned<Descriptor>>;
    safe fn CTFontManagerCreateFontDescriptorsFromData(data: Ref<'_, Data>) -> Option<Owned<Array>>;
}

// ───────────────────────── helpers ─────────────────────────

fn cg_affine(a: Affine) -> CGAffineTransform {
    let [a0, b, c, d, tx, ty] = a.as_coeffs();
    CGAffineTransform { a: a0, b, c, d, tx, ty }
}

fn pt(p: Point) -> CGPoint {
    CGPoint { x: p.x, y: p.y }
}

fn rgba(c: Color) -> [f64; 4] {
    let [r, g, b, a] = c.components;
    [r.clamp(0.0, 1.0) as f64, g.clamp(0.0, 1.0) as f64, b.clamp(0.0, 1.0) as f64, a.clamp(0.0, 1.0) as f64]
}

fn cf_to_string(s: Ref<'_, Str>) -> String {
    let mut buf = vec![0u8; 512];
    // SAFETY: a live string, and a buffer of the length passed, which the call fills with a C string.
    let ok = unsafe { CFStringGetCString(s, buf.as_mut_ptr() as *mut c_char, buf.len() as CFIndex, kCFStringEncodingUTF8) };
    if ok == 0 {
        return String::new();
    }
    let end = buf.iter().position(|&b| b == 0).unwrap_or(buf.len());
    String::from_utf8_lossy(&buf[..end]).into_owned()
}

/// A CGPath from any kurbo shape; `transform` bakes an affine into the points
/// (for clips, which must not disturb the CTM).
fn cg_path(shape: &impl Shape, transform: Option<Affine>) -> Option<Owned<Path>> {
    let owned = CGPathCreateMutable()?;
    let path = owned.get();
    let t = |p: Point| transform.map_or(p, |a| a * p);
    let mut open = false;
    for el in shape.path_elements(TOLERANCE) {
        match el {
            PathEl::MoveTo(p) => {
                let p = t(p);
                CGPathMoveToPoint(path, None, p.x, p.y);
                open = true;
            }
            PathEl::LineTo(p) => {
                let p = t(p);
                if open {
                    CGPathAddLineToPoint(path, None, p.x, p.y);
                } else {
                    CGPathMoveToPoint(path, None, p.x, p.y);
                    open = true;
                }
            }
            PathEl::QuadTo(c, p) => {
                let (c, p) = (t(c), t(p));
                if !open {
                    CGPathMoveToPoint(path, None, c.x, c.y);
                    open = true;
                }
                CGPathAddQuadCurveToPoint(path, None, c.x, c.y, p.x, p.y);
            }
            PathEl::CurveTo(c1, c2, p) => {
                let (c1, c2, p) = (t(c1), t(c2), t(p));
                if !open {
                    CGPathMoveToPoint(path, None, c1.x, c1.y);
                    open = true;
                }
                CGPathAddCurveToPoint(path, None, c1.x, c1.y, c2.x, c2.y, p.x, p.y);
            }
            PathEl::ClosePath => {
                if open {
                    CGPathCloseSubpath(path);
                }
                open = false;
            }
        }
    }
    Some(owned)
}

fn blend_mode(b: BlendMode) -> i32 {
    // CGBlendMode numbering; peniko's HardLight/SoftLight are swapped relative to CG.
    match b.compose {
        Compose::SrcOver => match b.mix {
            Mix::Normal => 0,
            Mix::Multiply => 1,
            Mix::Screen => 2,
            Mix::Overlay => 3,
            Mix::Darken => 4,
            Mix::Lighten => 5,
            Mix::ColorDodge => 6,
            Mix::ColorBurn => 7,
            Mix::HardLight => 9,
            Mix::SoftLight => 8,
            Mix::Difference => 10,
            Mix::Exclusion => 11,
            Mix::Hue => 12,
            Mix::Saturation => 13,
            Mix::Color => 14,
            Mix::Luminosity => 15,
        },
        Compose::Clear => 16,
        Compose::Copy => 17,
        Compose::SrcIn => 18,
        Compose::SrcOut => 19,
        Compose::SrcAtop => 20,
        Compose::DestOver => 21,
        Compose::DestIn => 22,
        Compose::DestOut => 23,
        Compose::DestAtop => 24,
        Compose::Xor => 25,
        Compose::Plus | Compose::PlusLighter => 27,
        Compose::Dest => 0,
    }
}

fn is_plain(b: BlendMode) -> bool {
    matches!(b.compose, Compose::SrcOver) && matches!(b.mix, Mix::Normal)
}

/// Colour at `t` along the stops, linearly in sRGB (what CG does too).
fn sample_stops(stops: &ColorStops, t: f32) -> [f64; 4] {
    let n = stops.len();
    if n == 0 {
        return [0.0; 4];
    }
    let col = |i: usize| stops[i].color.to_alpha_color::<Srgb>();
    if t <= stops[0].offset {
        return rgba(col(0));
    }
    for i in 1..n {
        if t <= stops[i].offset {
            let (a, b) = (stops[i - 1], stops[i]);
            let span = (b.offset - a.offset).max(1e-6);
            let f = ((t - a.offset) / span).clamp(0.0, 1.0);
            let ca = col(i - 1).components;
            let cb = col(i).components;
            let mut out = [0.0; 4];
            for k in 0..4 {
                out[k] = (ca[k] + (cb[k] - ca[k]) * f).clamp(0.0, 1.0) as f64;
            }
            return out;
        }
    }
    rgba(col(n - 1))
}

// ───────────────────────── font cache ─────────────────────────

#[derive(Hash, PartialEq, Eq)]
struct FontKey {
    blob: u64,
    index: u32,
    size: u32,
    coords: Vec<i16>,
}

struct Fonts {
    /// (blob id, face index) → CTFont at a nominal size, created from the font bytes.
    base: HashMap<(u64, u32), Option<Owned<Font>>>,
    sized: HashMap<FontKey, Option<Owned<Font>>>,
}
// SAFETY: CTFont objects are immutable and CoreText allows their use from any thread; CFRetain and CFRelease are
// thread-safe.
unsafe impl Send for Fonts {}
static FONTS: OnceLock<Mutex<Fonts>> = OnceLock::new();

fn fonts() -> &'static Mutex<Fonts> {
    FONTS.get_or_init(|| Mutex::new(Fonts { base: HashMap::new(), sized: HashMap::new() }))
}

/// The PostScript name skrifa reads from the face; the fallback lookup key.
fn postscript_name(font: &FontData) -> Option<String> {
    let fr = skrifa::FontRef::from_index(font.data.data(), font.index).ok()?;
    fr.localized_strings(skrifa::string::StringId::POSTSCRIPT_NAME).english_or_first().map(|s| s.to_string())
}

/// User-space values for the non-default variation axes (normalized F2Dot14 → axis units).
fn axis_values(font: &FontData, coords: &[NormalizedCoord]) -> Vec<(u32, f64)> {
    let Ok(fr) = skrifa::FontRef::from_index(font.data.data(), font.index) else { return Vec::new() };
    let mut out = Vec::new();
    for (i, axis) in fr.axes().iter().enumerate() {
        let n = coords.get(i).copied().unwrap_or(0) as f64 / 16384.0;
        if n == 0.0 {
            continue;
        }
        let (min, def, max) = (axis.min_value() as f64, axis.default_value() as f64, axis.max_value() as f64);
        let v = if n < 0.0 { def + n * (def - min) } else { def + n * (max - def) };
        out.push((u32::from_be_bytes(axis.tag().to_be_bytes()), v));
    }
    out
}

fn base_font(font: &FontData) -> Option<Owned<Font>> {
    let key = (font.data.id(), font.index);
    if let Some(f) = fonts().lock().unwrap().base.get(&key) {
        return f.as_ref().map(Owned::retained);
    }
    let mut created: Option<Owned<Font>> = None;
    // Open the very bytes parley shaped with. CoreText lists one descriptor per face of a
    // collection, but for a variable font it lists every named instance (SF: 369, Ultralight
    // first), so the face is picked by the PostScript name skrifa reads from the default
    // instance; the collection index is the fallback. Hidden system fonts cannot be
    // created by name (".SFNS-Regular" yields Times), hence no name lookup.
    let want = postscript_name(font);
    if let Some(descs) = data_copy(font.data.data()).and_then(|data| CTFontManagerCreateFontDescriptorsFromData(data.get())) {
        let n = CFArrayGetCount(descs.get());
        let mut by_index: Option<Owned<Font>> = None;
        for i in 0..n {
            // SAFETY: i < n, the array's count; the descriptor lives as long as the array, which `Ref` borrows.
            let desc = unsafe { CFArrayGetValueAtIndex(descs.get(), i) };
            let Some(f) = CTFontCreateWithFontDescriptor(desc, 12.0, None) else { continue };
            let name = CTFontCopyPostScriptName(f.get()).map(|ps| cf_to_string(ps.get())).unwrap_or_default();
            if want.as_deref() == Some(name.as_str()) {
                created = Some(f);
                break;
            }
            if i == font.index as CFIndex || (by_index.is_none() && i == 0) {
                by_index = Some(f);
            }
        }
        created = created.or(by_index);
    }
    if created.is_none() {
        log::warn!("CoreText could not open font blob {} face {}", font.data.id(), font.index);
    }
    let out = created.as_ref().map(Owned::retained);
    fonts().lock().unwrap().base.insert(key, created);
    out
}

/// A CFData holding a copy of `bytes`.
fn data_copy(bytes: &[u8]) -> Option<Owned<Data>> {
    // SAFETY: the pointer and length of one slice, which CoreFoundation copies during the call.
    unsafe { CFDataCreate(null(), bytes.as_ptr(), bytes.len() as CFIndex) }
}

fn number_i32(value: i32) -> Option<Owned<Number>> {
    // SAFETY: a pointer to the type that the constant names, read during the call.
    unsafe { CFNumberCreate(null(), kCFNumberSInt32Type, (&raw const value).cast()) }
}

fn number_f64(value: f64) -> Option<Owned<Number>> {
    // SAFETY: a pointer to the type that the constant names, read during the call.
    unsafe { CFNumberCreate(null(), kCFNumberDoubleType, (&raw const value).cast()) }
}

/// The dictionary of `keys[i]`: `values[i]`.
fn dictionary(keys: &[Ref<'_, Any>], values: &[Ref<'_, Any>]) -> Option<Owned<Dictionary>> {
    let count = keys.len().min(values.len()) as CFIndex;
    // SAFETY: `count` live objects in each array (`Ref`), retained by the dictionary through the CF type callbacks.
    unsafe {
        CFDictionaryCreate(null(), keys.as_ptr(), values.as_ptr(), count, &raw const kCFTypeDictionaryKeyCallBacks, &raw const kCFTypeDictionaryValueCallBacks)
    }
}

fn sized_font(font: &FontData, size: f32, coords: &[NormalizedCoord]) -> Option<Owned<Font>> {
    let key = FontKey { blob: font.data.id(), index: font.index, size: size.to_bits(), coords: coords.to_vec() };
    if let Some(f) = fonts().lock().unwrap().sized.get(&key) {
        return f.as_ref().map(Owned::retained);
    }
    let out = base_font(font).and_then(|base| {
        let axes = axis_values(font, coords);
        if axes.is_empty() {
            return CTFontCreateCopyWithAttributes(base.get(), size as f64, None, None);
        }
        let mut keys = Vec::new();
        let mut vals = Vec::new();
        for (tag, v) in &axes {
            keys.push(number_i32(*tag as i32)?);
            vals.push(number_f64(*v)?);
        }
        fn refs(n: &[Owned<Number>]) -> Vec<Ref<'_, Any>> {
            n.iter().map(|n| n.get().any()).collect()
        }
        let variation = dictionary(&refs(&keys), &refs(&vals))?;
        let attrs = dictionary(&[kCTFontVariationAttribute.any()], &[variation.get().any()])?;
        let desc = CTFontDescriptorCreateWithAttributes(attrs.get())?;
        CTFontCreateCopyWithAttributes(base.get(), size as f64, None, Some(desc.get()))
    });
    let result = out.as_ref().map(Owned::retained);
    let mut cache = fonts().lock().unwrap();
    if cache.sized.len() > 4096 {
        cache.sized.clear();
    }
    cache.sized.insert(key, out);
    result
}

// ───────────────────────── image cache ─────────────────────────

struct Images(HashMap<u64, Option<Owned<Image>>>);
// SAFETY: CGImage objects are immutable; CoreGraphics allows their use, retain and release from any thread.
unsafe impl Send for Images {}
static IMAGES: OnceLock<Mutex<Images>> = OnceLock::new();

fn cg_image_from_rgba(width: usize, height: usize, bytes: &[u8], bitmap_info: u32) -> Option<Owned<Image>> {
    let size = width.checked_mul(height)?.checked_mul(4)?;
    if size == 0 {
        return None;
    }
    let data = data_copy(bytes.get(..size)?)?;
    let provider = CGDataProviderCreateWithCFData(data.get())?;
    let space = CGColorSpaceCreateDeviceRGB()?;
    // SAFETY: the provider holds `size` = height rows of width * 4 bytes, as the other arguments say; no decode array.
    unsafe { CGImageCreate(width, height, 8, 32, width * 4, space.get(), bitmap_info, provider.get(), null(), true, kCGRenderingIntentDefault) }
}

fn cached_image(image: &ImageData) -> Option<Owned<Image>> {
    let cache = IMAGES.get_or_init(|| Mutex::new(Images(HashMap::new())));
    let id = image.data.id();
    if let Some(p) = cache.lock().unwrap().0.get(&id) {
        return p.as_ref().map(Owned::retained);
    }
    let info = match (image.format, image.alpha_type) {
        (ImageFormat::Rgba8, ImageAlphaType::AlphaPremultiplied) => kCGImageAlphaPremultipliedLast | kCGBitmapByteOrder32Big,
        (ImageFormat::Rgba8, ImageAlphaType::Alpha) => kCGImageAlphaLast | kCGBitmapByteOrder32Big,
        (ImageFormat::Bgra8, ImageAlphaType::AlphaPremultiplied) => kCGImageAlphaPremultipliedFirst | kCGBitmapByteOrder32Little,
        (ImageFormat::Bgra8, ImageAlphaType::Alpha) => kCGImageAlphaFirst | kCGBitmapByteOrder32Little,
        _ => return None,
    };
    let img = cg_image_from_rgba(image.width as usize, image.height as usize, image.data.data(), info);
    let result = img.as_ref().map(Owned::retained);
    let mut cache = cache.lock().unwrap();
    if cache.0.len() > 256 {
        cache.0.clear();
    }
    cache.0.insert(id, img);
    result
}

// ───────────────────────── blurred rounded rect ─────────────────────────
// Analytic Gaussian blur of a rounded rectangle (Evan Wallace's approximation, the
// same family vello_cpu uses), so `draw_box_shadow` matches the vello backend.

fn erf(x: f64) -> f64 {
    let s = x.signum();
    let a = x.abs();
    let mut t = 1.0 + (0.278393 + (0.230389 + 0.078108 * (a * a)) * a) * a;
    t *= t;
    s - s / (t * t)
}

fn gaussian(x: f64, sigma: f64) -> f64 {
    (-(x * x) / (2.0 * sigma * sigma)).exp() / ((2.0 * std::f64::consts::PI).sqrt() * sigma)
}

fn shadow_x(x: f64, y: f64, sigma: f64, corner: f64, half: (f64, f64)) -> f64 {
    let delta = (half.1 - corner - y.abs()).min(0.0);
    let curved = half.0 - corner + (corner * corner - delta * delta).max(0.0).sqrt();
    let k = 0.5f64.sqrt() / sigma;
    let lo = 0.5 + 0.5 * erf((x - curved) * k);
    let hi = 0.5 + 0.5 * erf((x + curved) * k);
    hi - lo
}

fn rounded_box_shadow(rect: Rect, p: Point, sigma: f64, corner: f64) -> f64 {
    let center = rect.center();
    let half = (rect.width() / 2.0, rect.height() / 2.0);
    let (px, py) = (p.x - center.x, p.y - center.y);
    let low = py - half.1;
    let high = py + half.1;
    let start = (-3.0 * sigma).clamp(low, high);
    let end = (3.0 * sigma).clamp(low, high);
    let step = (end - start) / 4.0;
    let mut y = start + step * 0.5;
    let mut value = 0.0;
    for _ in 0..4 {
        value += shadow_x(px, py - y, sigma, corner, half) * gaussian(y, sigma) * step;
        y += step;
    }
    value.clamp(0.0, 1.0)
}

/// A gradient over device RGB: four colour components for every location.
fn gradient(components: &[f64], locations: &[f64]) -> Option<Owned<CgGradient>> {
    let space = CGColorSpaceCreateDeviceRGB()?;
    let count = locations.len().min(components.len() / 4);
    // SAFETY: `count` locations and 4 * `count` components are inside the slices, copied during the call.
    unsafe { CGGradientCreateWithColorComponents(space.get(), components.as_ptr(), locations.as_ptr(), count) }
}

// ───────────────────────── the scene ─────────────────────────

pub struct CgScene {
    ctx: Owned<Context>,
    /// For each pushed layer: whether a transparency layer was begun.
    layers: Vec<bool>,
}

impl CgScene {
    fn set_fill(&self, c: [f64; 4]) {
        CGContextSetRGBFillColor(self.ctx.get(), c[0], c[1], c[2], c[3]);
    }

    fn set_stroke(&self, c: [f64; 4]) {
        CGContextSetRGBStrokeColor(self.ctx.get(), c[0], c[1], c[2], c[3]);
    }

    fn clip_current_path(&self, fill: Fill) {
        match fill {
            Fill::NonZero => CGContextClip(self.ctx.get()),
            Fill::EvenOdd => CGContextEOClip(self.ctx.get()),
        }
    }

    fn draw_gradient(&self, g: &Gradient, bbox: CGRect) {
        let n = g.stops.len();
        if n == 0 {
            return;
        }
        if n == 1 {
            self.set_fill(rgba(g.stops[0].color.to_alpha_color::<Srgb>()));
            let rect = Rect::new(bbox.origin.x, bbox.origin.y, bbox.origin.x + bbox.size.width, bbox.origin.y + bbox.size.height);
            let Some(p) = cg_path(&rect, None) else { return };
            CGContextBeginPath(self.ctx.get());
            CGContextAddPath(self.ctx.get(), p.get());
            CGContextFillPath(self.ctx.get());
            return;
        }
        let options = if g.extend == Extend::Pad { kCGGradientDrawsBeforeStartLocation | kCGGradientDrawsAfterEndLocation } else { 0 };
        match &g.kind {
            GradientKind::Linear(l) => {
                let (comps, locs) = Self::ramp(&g.stops);
                let Some(grad) = gradient(&comps, &locs) else { return };
                CGContextDrawLinearGradient(self.ctx.get(), grad.get(), pt(l.start), pt(l.end), options);
            }
            GradientKind::Radial(r) => {
                let (comps, locs) = Self::ramp(&g.stops);
                let Some(grad) = gradient(&comps, &locs) else { return };
                CGContextDrawRadialGradient(self.ctx.get(), grad.get(), pt(r.start_center), r.start_radius as f64, pt(r.end_center), r.end_radius as f64, options);
            }
            GradientKind::Sweep(s) => {
                // No native conic gradient in CG: 96 flat wedges around the centre.
                let c = s.center;
                let corners = [
                    (bbox.origin.x, bbox.origin.y),
                    (bbox.origin.x + bbox.size.width, bbox.origin.y),
                    (bbox.origin.x, bbox.origin.y + bbox.size.height),
                    (bbox.origin.x + bbox.size.width, bbox.origin.y + bbox.size.height),
                ];
                let radius = corners.iter().map(|(x, y)| ((x - c.x).powi(2) + (y - c.y).powi(2)).sqrt()).fold(1.0, f64::max) + 2.0;
                let (a0, a1) = (s.start_angle as f64, s.end_angle as f64);
                let span = if (a1 - a0).abs() < 1e-6 { std::f64::consts::TAU } else { a1 - a0 };
                let wedges = 96;
                let step = std::f64::consts::TAU / wedges as f64;
                for i in 0..wedges {
                    let th0 = a0 + i as f64 * step;
                    let th1 = th0 + step * 1.02;
                    let mid = (th0 + step * 0.5 - a0) / span;
                    let t = match g.extend {
                        Extend::Pad => mid.clamp(0.0, 1.0),
                        Extend::Repeat => mid.rem_euclid(1.0),
                        Extend::Reflect => {
                            let m = mid.rem_euclid(2.0);
                            if m > 1.0 { 2.0 - m } else { m }
                        }
                    };
                    self.set_fill(sample_stops(&g.stops, t as f32));
                    let Some(owned) = CGPathCreateMutable() else { return };
                    let path = owned.get();
                    CGPathMoveToPoint(path, None, c.x, c.y);
                    CGPathAddLineToPoint(path, None, c.x + radius * th0.cos(), c.y + radius * th0.sin());
                    CGPathAddLineToPoint(path, None, c.x + radius * th1.cos(), c.y + radius * th1.sin());
                    CGPathCloseSubpath(path);
                    CGContextBeginPath(self.ctx.get());
                    CGContextAddPath(self.ctx.get(), path);
                    CGContextFillPath(self.ctx.get());
                }
            }
        }
    }

    fn ramp(stops: &ColorStops) -> (Vec<f64>, Vec<f64>) {
        let mut comps = Vec::with_capacity(stops.len() * 4);
        let mut locs = Vec::with_capacity(stops.len());
        for s in stops.iter() {
            comps.extend_from_slice(&rgba(s.color.to_alpha_color::<Srgb>()));
            locs.push(s.offset.clamp(0.0, 1.0) as f64);
        }
        (comps, locs)
    }

    /// Draws an image brush over the current clip: image px (0,0)-(w,h) in the current user space.
    fn draw_image_brush(&self, brush: ImageBrushRef<'_>) {
        let Some(img) = cached_image(brush.image) else { return };
        let (w, h) = (brush.image.width as f64, brush.image.height as f64);
        CGContextSetInterpolationQuality(
            self.ctx.get(),
            match brush.sampler.quality {
                ImageQuality::Low => 1,
                ImageQuality::Medium => 2,
                ImageQuality::High => 3,
            },
        );
        if brush.sampler.alpha < 1.0 {
            CGContextSetAlpha(self.ctx.get(), brush.sampler.alpha.clamp(0.0, 1.0) as f64);
        }
        // CG images are y-up: flip the image box.
        CGContextTranslateCTM(self.ctx.get(), 0.0, h);
        CGContextScaleCTM(self.ctx.get(), 1.0, -1.0);
        let rect = CGRect { origin: CGPoint { x: 0.0, y: 0.0 }, size: CGSize { width: w, height: h } };
        if brush.sampler.x_extend == Extend::Repeat || brush.sampler.y_extend == Extend::Repeat {
            CGContextDrawTiledImage(self.ctx.get(), rect, img.get());
        } else {
            CGContextDrawImage(self.ctx.get(), rect, img.get());
        }
    }

    /// Fills or clips the current path with `paint`; the path is already on the context.
    fn paint_current_path(&self, fill: Fill, paint: PaintRef<'_>, brush_transform: Option<Affine>, bbox: CGRect) {
        match paint {
            Paint::Solid(c) => {
                self.set_fill(rgba(c));
                match fill {
                    Fill::NonZero => CGContextFillPath(self.ctx.get()),
                    Fill::EvenOdd => CGContextEOFillPath(self.ctx.get()),
                }
            }
            Paint::Gradient(g) => {
                self.clip_current_path(fill);
                if let Some(bt) = brush_transform {
                    CGContextConcatCTM(self.ctx.get(), cg_affine(bt));
                }
                self.draw_gradient(g, bbox);
            }
            Paint::Image(img) => {
                self.clip_current_path(fill);
                if let Some(bt) = brush_transform {
                    CGContextConcatCTM(self.ctx.get(), cg_affine(bt));
                }
                self.draw_image_brush(img);
            }
            Paint::Resource(_) | Paint::Custom(_) => {}
        }
    }

    fn set_stroke_style(&self, style: &Stroke) {
        CGContextSetLineWidth(self.ctx.get(), style.width);
        CGContextSetLineJoin(
            self.ctx.get(),
            match style.join {
                Join::Miter => 0,
                Join::Round => 1,
                Join::Bevel => 2,
            },
        );
        CGContextSetLineCap(
            self.ctx.get(),
            match style.start_cap {
                Cap::Butt => 0,
                Cap::Round => 1,
                Cap::Square => 2,
            },
        );
        CGContextSetMiterLimit(self.ctx.get(), style.miter_limit);
        if !style.dash_pattern.is_empty() {
            let dashes: Vec<f64> = style.dash_pattern.iter().copied().collect();
            // SAFETY: the pointer and length of one vector, copied during the call.
            unsafe { CGContextSetLineDash(self.ctx.get(), style.dash_offset, dashes.as_ptr(), dashes.len()) };
        }
    }

    /// Intersects the clip with `clip`, transformed; an empty clip stays unchanged when no path could be made.
    fn clip_to(&self, fill: Fill, transform: Affine, clip: &impl Shape) {
        let Some(path) = cg_path(clip, Some(transform)) else { return };
        CGContextBeginPath(self.ctx.get());
        CGContextAddPath(self.ctx.get(), path.get());
        self.clip_current_path(fill);
    }

    /// Makes `shape` the context's path; its bounding box.
    fn add_path(&self, shape: &impl Shape) -> Option<CGRect> {
        let path = cg_path(shape, None)?;
        CGContextBeginPath(self.ctx.get());
        CGContextAddPath(self.ctx.get(), path.get());
        Some(CGPathGetBoundingBox(path.get()))
    }

    fn finish(&mut self) {
        while !self.layers.is_empty() {
            self.pop_layer();
        }
    }
}

impl RenderContext for CgScene {}

impl PaintScene for CgScene {
    fn reset(&mut self) {}

    fn push_layer(
        &mut self,
        fill: Fill,
        blend: impl Into<BlendMode>,
        alpha: f32,
        transform: Affine,
        clip: &impl Shape,
        _filter: Option<Arc<Filter>>,
        _backdrop_filter: Option<Arc<Filter>>,
    ) {
        let blend = blend.into();
        CGContextSaveGState(self.ctx.get());
        self.clip_to(fill, transform, clip);
        let composite = alpha < 1.0 || !is_plain(blend);
        if composite {
            CGContextSetAlpha(self.ctx.get(), alpha.clamp(0.0, 1.0) as f64);
            CGContextSetBlendMode(self.ctx.get(), blend_mode(blend));
            CGContextBeginTransparencyLayer(self.ctx.get(), None);
        }
        self.layers.push(composite);
    }

    fn push_clip_layer(&mut self, fill: Fill, transform: Affine, clip: &impl Shape) {
        CGContextSaveGState(self.ctx.get());
        self.clip_to(fill, transform, clip);
        self.layers.push(false);
    }

    fn pop_layer(&mut self) {
        if let Some(composite) = self.layers.pop() {
            if composite {
                CGContextEndTransparencyLayer(self.ctx.get());
            }
            CGContextRestoreGState(self.ctx.get());
        }
    }

    fn stroke<'a>(&mut self, style: &Stroke, transform: Affine, brush: impl Into<PaintRef<'a>>, brush_transform: Option<Affine>, shape: &impl Shape) {
        let paint: PaintRef<'a> = brush.into();
        CGContextSaveGState(self.ctx.get());
        CGContextConcatCTM(self.ctx.get(), cg_affine(transform));
        let Some(bbox) = self.add_path(shape) else {
            CGContextRestoreGState(self.ctx.get());
            return;
        };
        self.set_stroke_style(style);
        match paint {
            Paint::Solid(c) => {
                self.set_stroke(rgba(c));
                CGContextStrokePath(self.ctx.get());
            }
            other => {
                CGContextReplacePathWithStrokedPath(self.ctx.get());
                self.paint_current_path(Fill::NonZero, other, brush_transform, bbox);
            }
        }
        CGContextRestoreGState(self.ctx.get());
    }

    fn fill<'a>(&mut self, style: Fill, transform: Affine, brush: impl Into<PaintRef<'a>>, brush_transform: Option<Affine>, shape: &impl Shape) {
        let paint: PaintRef<'a> = brush.into();
        CGContextSaveGState(self.ctx.get());
        CGContextConcatCTM(self.ctx.get(), cg_affine(transform));
        let Some(bbox) = self.add_path(shape) else {
            CGContextRestoreGState(self.ctx.get());
            return;
        };
        self.paint_current_path(style, paint, brush_transform, bbox);
        CGContextRestoreGState(self.ctx.get());
    }

    fn draw_glyphs<'a, 's: 'a>(
        &'s mut self,
        font: &'a FontData,
        font_size: f32,
        _hint: bool,
        normalized_coords: &'a [NormalizedCoord],
        _embolden: kurbo::Vec2,
        style: impl Into<StyleRef<'a>>,
        brush: impl Into<PaintRef<'a>>,
        brush_alpha: f32,
        transform: Affine,
        glyph_transform: Option<Affine>,
        glyphs: impl Iterator<Item = Glyph> + Clone,
    ) {
        let paint: PaintRef<'a> = brush.into();
        let mut color = match paint {
            Paint::Solid(c) => rgba(c),
            Paint::Gradient(g) => sample_stops(&g.stops, 0.0),
            _ => return,
        };
        color[3] *= brush_alpha.clamp(0.0, 1.0) as f64;
        let mut ids: Vec<CGGlyph> = Vec::new();
        let mut positions: Vec<CGPoint> = Vec::new();
        for g in glyphs {
            if g.id > u16::MAX as u32 {
                continue;
            }
            ids.push(g.id as CGGlyph);
            // y negated: the run is drawn with the CTM flipped back to y-up (below).
            positions.push(CGPoint { x: g.x as f64, y: -(g.y as f64) });
        }
        if ids.is_empty() {
            return;
        }
        let Some(ct) = sized_font(font, font_size, normalized_coords) else { return };
        CGContextSaveGState(self.ctx.get());
        CGContextConcatCTM(self.ctx.get(), cg_affine(transform));
        // Glyph outlines are y-up in font space and CoreText refuses a mirrored text
        // matrix, so flip the CTM back to y-up for the run and negate the baselines.
        // A glyph transform (synthetic italic skew) is conjugated into that space.
        CGContextScaleCTM(self.ctx.get(), 1.0, -1.0);
        let tm = Affine::FLIP_Y * glyph_transform.unwrap_or(Affine::IDENTITY) * Affine::FLIP_Y;
        CGContextSetTextMatrix(self.ctx.get(), cg_affine(tm));
        match style.into() {
            StyleRef::Fill(_) => {
                CGContextSetTextDrawingMode(self.ctx.get(), kCGTextFill);
                self.set_fill(color);
            }
            StyleRef::Stroke(s) => {
                CGContextSetTextDrawingMode(self.ctx.get(), kCGTextStroke);
                self.set_stroke(color);
                self.set_stroke_style(s);
            }
        }
        // SAFETY: as many positions as glyph ids (pushed in pairs above), `ids.len()` of each, read during the call.
        unsafe { CTFontDrawGlyphs(ct.get(), ids.as_ptr(), positions.as_ptr(), ids.len(), self.ctx.get()) };
        CGContextRestoreGState(self.ctx.get());
    }

    fn draw_box_shadow(&mut self, transform: Affine, rect: Rect, brush: Color, radius: f64, std_dev: f64) {
        let color = rgba(brush);
        if color[3] <= 0.0 || rect.is_zero_area() && std_dev <= 0.0 {
            return;
        }
        if std_dev < 0.05 {
            self.fill(Fill::NonZero, transform, brush, None, &RoundedRect::from_rect(rect, radius));
            return;
        }
        let sigma = std_dev;
        let pad = (3.0 * sigma).ceil();
        let x0 = (rect.x0 - pad).floor();
        let y0 = (rect.y0 - pad).floor();
        let x1 = (rect.x1 + pad).ceil();
        let y1 = (rect.y1 + pad).ceil();
        let (w, h) = ((x1 - x0) as usize, (y1 - y0) as usize);
        if w == 0 || h == 0 || w * h > 16_000_000 {
            return;
        }
        let corner = radius.clamp(0.0, rect.width().min(rect.height()) / 2.0);
        let mut px = vec![0u8; w * h * 4];
        for j in 0..h {
            for i in 0..w {
                let p = Point::new(x0 + i as f64 + 0.5, y0 + j as f64 + 0.5);
                let a = rounded_box_shadow(rect, p, sigma, corner) * color[3];
                if a <= 0.0 {
                    continue;
                }
                let o = (j * w + i) * 4;
                px[o] = (color[0] * a * 255.0 + 0.5) as u8;
                px[o + 1] = (color[1] * a * 255.0 + 0.5) as u8;
                px[o + 2] = (color[2] * a * 255.0 + 0.5) as u8;
                px[o + 3] = (a * 255.0 + 0.5) as u8;
            }
        }
        let Some(img) = cg_image_from_rgba(w, h, &px, kCGImageAlphaPremultipliedLast | kCGBitmapByteOrder32Big) else { return };
        CGContextSaveGState(self.ctx.get());
        CGContextConcatCTM(self.ctx.get(), cg_affine(transform));
        CGContextTranslateCTM(self.ctx.get(), x0, y0 + h as f64);
        CGContextScaleCTM(self.ctx.get(), 1.0, -1.0);
        CGContextSetInterpolationQuality(self.ctx.get(), 1);
        CGContextDrawImage(self.ctx.get(), CGRect { origin: CGPoint { x: 0.0, y: 0.0 }, size: CGSize { width: w as f64, height: h as f64 } }, img.get());
        CGContextRestoreGState(self.ctx.get());
    }
}

// ───────────────────────── the image renderer ─────────────────────────

/// Paints an anyrender scene into a premultiplied RGBA8 buffer through a CGBitmapContext.
pub struct CgImageRenderer {
    width: u32,
    height: u32,
}

impl RenderContext for CgImageRenderer {}

impl ImageRenderer for CgImageRenderer {
    type ScenePainter<'a> = CgScene;

    fn new(width: u32, height: u32) -> Self {
        Self { width, height }
    }

    fn resize(&mut self, width: u32, height: u32) {
        self.width = width;
        self.height = height;
    }

    fn reset(&mut self) {}

    fn render_to_vec<F: FnOnce(&mut Self::ScenePainter<'_>)>(&mut self, draw_fn: F, vec: &mut Vec<u8>) {
        vec.resize(self.width as usize * self.height as usize * 4, 0);
        self.render(draw_fn, vec);
    }

    fn render<F: FnOnce(&mut Self::ScenePainter<'_>)>(&mut self, draw_fn: F, buffer: &mut [u8]) {
        let (w, h) = (self.width as usize, self.height as usize);
        if w == 0 || h == 0 || buffer.len() < w * h * 4 {
            return;
        }
        buffer[..w * h * 4].fill(0);
        let Some(space) = CGColorSpaceCreateDeviceRGB() else { return };
        // SAFETY: `buffer` holds h rows of w * 4 bytes (checked above) and outlives the context, which is dropped with
        // `scene` before this function returns.
        let ctx = unsafe {
            CGBitmapContextCreate(buffer.as_mut_ptr() as *mut c_void, w, h, 8, w * 4, space.get(), kCGImageAlphaPremultipliedLast | kCGBitmapByteOrder32Big)
        };
        let Some(owned) = ctx else {
            log::error!("CGBitmapContextCreate failed for {w}×{h}");
            return;
        };
        {
            let ctx = owned.get();
            // y-down like the scene; text the way UIKit/AppKit layers draw it: grayscale
            // antialiasing, subpixel positioning, no LCD smoothing on a transparent bitmap.
            CGContextTranslateCTM(ctx, 0.0, h as f64);
            CGContextScaleCTM(ctx, 1.0, -1.0);
            CGContextSetAllowsAntialiasing(ctx, true);
            CGContextSetShouldAntialias(ctx, true);
            CGContextSetAllowsFontSmoothing(ctx, false);
            CGContextSetShouldSmoothFonts(ctx, false);
            CGContextSetAllowsFontSubpixelPositioning(ctx, true);
            CGContextSetShouldSubpixelPositionFonts(ctx, true);
            CGContextSetAllowsFontSubpixelQuantization(ctx, false);
            CGContextSetShouldSubpixelQuantizeFonts(ctx, false);
        }
        let mut scene = CgScene { ctx: owned, layers: Vec::new() };
        draw_fn(&mut scene);
        scene.finish();
    }
}

/// Diagnostics: what CoreText calls the face behind a parley font (None when it could not be opened).
pub fn coretext_name(font: &FontData) -> Option<String> {
    let f = base_font(font)?;
    Some(CTFontCopyPostScriptName(f.get()).map(|ps| cf_to_string(ps.get())).unwrap_or_default())
}

#[cfg(test)]
mod tests {
    use super::*;
    use anyrender::render_to_buffer;
    use kurbo::BezPath;
    use peniko::color::palette::css::{BLACK, BLUE, RED};

    fn pixel(buf: &[u8], w: usize, x: usize, y: usize) -> [u8; 4] {
        let i = (y * w + x) * 4;
        [buf[i], buf[i + 1], buf[i + 2], buf[i + 3]]
    }

    #[test]
    fn fills_land_y_down_in_rgba() {
        let buf = render_to_buffer::<CgImageRenderer, _>(
            |s| {
                s.fill(Fill::NonZero, Affine::IDENTITY, RED, None, &Rect::new(0.0, 0.0, 100.0, 50.0));
                s.fill(Fill::NonZero, Affine::translate((80.0, 80.0)), BLUE, None, &Rect::new(0.0, 0.0, 10.0, 10.0));
            },
            100,
            100,
        );
        assert_eq!(pixel(&buf, 100, 50, 25), [255, 0, 0, 255], "top half red");
        assert_eq!(pixel(&buf, 100, 50, 75), [0, 0, 0, 0], "bottom half empty");
        assert_eq!(pixel(&buf, 100, 85, 85), [0, 0, 255, 255], "translated square");
    }

    #[test]
    fn clip_layers_respect_fill_rule() {
        let path = BezPath::from_svg("M0 0H100V100H0Z M25 25H75V75H25Z").unwrap();
        for (fill, composite) in [(Fill::NonZero, false), (Fill::EvenOdd, false), (Fill::NonZero, true), (Fill::EvenOdd, true)] {
            let buf = render_to_buffer::<CgImageRenderer, _>(
                |s| {
                    if composite {
                        s.push_layer(fill, Mix::Normal, 0.5, Affine::IDENTITY, &path, None, None);
                    } else {
                        s.push_clip_layer(fill, Affine::IDENTITY, &path);
                    }
                    s.fill(Fill::NonZero, Affine::IDENTITY, RED, None, &Rect::new(0.0, 0.0, 100.0, 100.0));
                    s.pop_layer();
                },
                100,
                100,
            );
            let edge = pixel(&buf, 100, 10, 10);
            let hole = pixel(&buf, 100, 50, 50);
            // Premultiplied: a half-transparent layer halves red too.
            let want = if composite { 128 } else { 255 };
            assert!((edge[3] as i32 - want).abs() <= 2 && (edge[0] as i32 - want).abs() <= 2, "edge {edge:?} for composite={composite}");
            if fill == Fill::EvenOdd {
                assert_eq!(hole, [0, 0, 0, 0], "even-odd hole");
            } else {
                assert_eq!(hole, edge, "non-zero fills the hole");
            }
        }
    }

    #[test]
    fn box_shadow_sits_under_the_rect() {
        let buf = render_to_buffer::<CgImageRenderer, _>(
            |s| s.draw_box_shadow(Affine::IDENTITY, Rect::new(40.0, 40.0, 60.0, 60.0), BLACK, 0.0, 4.0),
            100,
            100,
        );
        assert!(pixel(&buf, 100, 50, 50)[3] > 240, "centre opaque: {:?}", pixel(&buf, 100, 50, 50));
        let edge = pixel(&buf, 100, 50, 64)[3];
        assert!(edge > 10 && edge < 200, "edge blurred: {edge}");
        assert_eq!(pixel(&buf, 100, 10, 10)[3], 0, "far away clear");
        assert_eq!(pixel(&buf, 100, 50, 80)[3], 0, "beyond 3σ clear");
    }

    #[test]
    fn system_fonts_resolve_to_their_default_instance() {
        use peniko::Blob;
        for path in ["/System/Library/Fonts/SFNS.ttf", "/System/Library/Fonts/Apple Color Emoji.ttc", "/System/Library/Fonts/Helvetica.ttc"] {
            let Ok(bytes) = std::fs::read(path) else { continue };
            let font = FontData { data: Blob::new(Arc::new(bytes)), index: 0 };
            let want = postscript_name(&font);
            assert_eq!(coretext_name(&font), want, "{path}");
        }
    }

    #[test]
    fn gradient_fill_spans_the_shape() {
        let g = Gradient::new_linear((0.0, 0.0), (100.0, 0.0)).with_stops([RED, BLUE]);
        let buf = render_to_buffer::<CgImageRenderer, _>(|s| s.fill(Fill::NonZero, Affine::IDENTITY, &g, None, &Rect::new(0.0, 0.0, 100.0, 100.0)), 100, 100);
        let left = pixel(&buf, 100, 2, 50);
        let right = pixel(&buf, 100, 97, 50);
        assert!(left[0] > 200 && left[2] < 60, "left red: {left:?}");
        assert!(right[2] > 200 && right[0] < 60, "right blue: {right:?}");
    }
}



