// Package capture produces review-only sheet layout suggestions, not semantic
// question recognition or OCR confidence. Callers must confirm regions, retain
// the original separately, and upload each crop before its original attachment
// through the existing upload/create/OCR flow. Nothing is persisted here.
package capture

import (
	"bytes"
	"context"
	"encoding/base64"
	"encoding/json"
	"errors"
	"fmt"
	"image"
	"image/color"
	"image/draw"
	"image/jpeg"
	_ "image/png"
	"math"
)

const (
	MaxRequestBytes = 17 << 20
	MaxImageBytes   = 10 << 20
	MaxCropBytes    = 10 << 20
	MaxPixels       = 20_000_000
	MaxDimension    = 20_000
	MaxRegions      = 20
	// MaxOutputBytes bounds the sum of base64 JPEG strings, excluding JSON.
	MaxOutputBytes = 16 << 20
	MaxCropPixels  = 40_000_000
)

var (
	ErrInvalid = errors.New("invalid capture")
	ErrLimit   = errors.New("capture limit exceeded")
)

type Rect struct {
	X      float64 `json:"x"`
	Y      float64 `json:"y"`
	Width  float64 `json:"width"`
	Height float64 `json:"height"`
}

// Rects rejects oversized JSON arrays while decoding, before allocating an
// attacker-controlled number of rectangles.
type Rects []Rect

func (rs *Rects) UnmarshalJSON(data []byte) error {
	if bytes.Equal(bytes.TrimSpace(data), []byte("null")) {
		*rs = nil
		return nil
	}
	dec := json.NewDecoder(bytes.NewReader(data))
	dec.DisallowUnknownFields()
	token, err := dec.Token()
	if err != nil || token != json.Delim('[') {
		return invalid("regions must be an array")
	}
	regions := make(Rects, 0)
	for dec.More() {
		if len(regions) == MaxRegions {
			return limit("at most 20 regions")
		}
		var region *struct {
			X      *float64 `json:"x"`
			Y      *float64 `json:"y"`
			Width  *float64 `json:"width"`
			Height *float64 `json:"height"`
		}
		if err := dec.Decode(&region); err != nil {
			return invalid("regions must contain numeric rectangles")
		}
		if region == nil || region.X == nil || region.Y == nil || region.Width == nil || region.Height == nil {
			return invalid("every region must contain numeric x, y, width and height")
		}
		regions = append(regions, Rect{X: *region.X, Y: *region.Y, Width: *region.Width, Height: *region.Height})
	}
	if _, err := dec.Token(); err != nil {
		return invalid("invalid regions array")
	}
	*rs = regions
	return nil
}

// Request accepts plain standard base64 JPEG/PNG bytes, never URLs or data URIs.
// Manual regions take precedence over AutoSplit and preserve caller ordering.
// Rotation and deskew are clockwise; deskew expands the white canvas to retain
// the entire image. Coordinates refer to that corrected canvas.
type Request struct {
	ImageBase64   string  `json:"image_base64"`
	Rotation      int     `json:"rotation"`
	DeskewDegrees float64 `json:"deskew_degrees"`
	AutoSplit     bool    `json:"auto_split"`
	Regions       Rects   `json:"regions,omitempty"`
}

type Region struct {
	Rect
	ImageBase64 string  `json:"image_base64"`
	Confidence  float64 `json:"confidence"`
}

type Response struct {
	Width         int      `json:"width"`
	Height        int      `json:"height"`
	Rotation      int      `json:"rotation"`
	DeskewDegrees float64  `json:"deskew_degrees"`
	Regions       []Region `json:"regions"`
	NeedsReview   bool     `json:"needs_review"`
	Warnings      []string `json:"warnings"`
}

func invalid(message string) error { return fmt.Errorf("%w: %s", ErrInvalid, message) }
func limit(message string) error   { return fmt.Errorf("%w: %s", ErrLimit, message) }
func finite(v float64) bool        { return !math.IsNaN(v) && !math.IsInf(v, 0) }

func validDimensions(w, h int) bool {
	return w > 0 && h > 0 && w <= MaxDimension && h <= MaxDimension && w <= MaxPixels/h
}

// Segment is bounded per invocation. HTTP callers must also bound body size and
// concurrent invocations. No automatic skew estimation is attempted.
func Segment(ctx context.Context, req Request) (*Response, error) {
	if req.Rotation != 0 && req.Rotation != 90 && req.Rotation != 180 && req.Rotation != 270 {
		return nil, invalid("rotation must be 0, 90, 180 or 270")
	}
	if !finite(req.DeskewDegrees) || math.Abs(req.DeskewDegrees) > 15 {
		return nil, invalid("deskew_degrees must be between -15 and 15")
	}
	if len(req.Regions) > MaxRegions {
		return nil, limit("at most 20 regions")
	}
	for _, r := range req.Regions {
		if !finite(r.X) || !finite(r.Y) || !finite(r.Width) || !finite(r.Height) ||
			r.X < 0 || r.Y < 0 || r.Width <= 0 || r.Height <= 0 ||
			r.Width > 1 || r.Height > 1 || r.X+r.Width > 1 || r.Y+r.Height > 1 {
			return nil, invalid("regions must be finite, nonempty normalized rectangles inside the corrected image")
		}
	}
	if len(req.ImageBase64) > base64.StdEncoding.EncodedLen(MaxImageBytes) {
		return nil, limit("encoded image exceeds 10 MiB")
	}
	data, err := base64.StdEncoding.Strict().DecodeString(req.ImageBase64)
	if err != nil || len(data) == 0 {
		return nil, invalid("image_base64 must contain plain base64 image bytes")
	}
	if len(data) > MaxImageBytes {
		return nil, limit("image exceeds 10 MiB")
	}
	cfg, format, err := image.DecodeConfig(bytes.NewReader(data))
	if err != nil || (format != "jpeg" && format != "png") {
		return nil, invalid("image must be JPEG or PNG")
	}
	if !validDimensions(cfg.Width, cfg.Height) {
		return nil, limit("image dimensions exceed 20 megapixels or 20000 pixels per side")
	}
	if err := ctx.Err(); err != nil {
		return nil, err
	}
	src, _, err := image.Decode(bytes.NewReader(data))
	if err != nil {
		return nil, invalid("malformed image")
	}
	corrected, err := correct(ctx, src, req.Rotation, req.DeskewDegrees)
	if err != nil {
		return nil, err
	}
	w, h := corrected.Bounds().Dx(), corrected.Bounds().Dy()
	resp := &Response{
		Width: w, Height: h, Rotation: req.Rotation, DeskewDegrees: req.DeskewDegrees,
		NeedsReview: true, Regions: []Region{},
		Warnings: []string{"Confirm every region before uploading. Confidence describes layout suggestions only, never OCR correctness. Retain the original separately."},
	}
	rects, confidence := req.Regions, 0.0
	if len(rects) == 0 {
		rects = []Rect{{Width: 1, Height: 1}}
		confidence = 0
		if req.AutoSplit {
			rects = suggest(corrected)
			if len(rects) > 1 {
				confidence = 0.65
				resp.Warnings = append(resp.Warnings, "Whitespace bands are layout suggestions, not recognized questions; a question and its figure may still need manual merging.")
			} else {
				resp.Warnings = append(resp.Warnings, "No reliable whitespace split found; full-page fallback. Adjust regions manually.")
			}
		} else {
			resp.Warnings = append(resp.Warnings, "No manual regions supplied; full-page fallback.")
		}
	}
	pixelRects := make([]image.Rectangle, len(rects))
	totalPixels := 0
	for i, r := range rects {
		// Floor both edges to avoid overlap between adjacent suggested bands.
		b := image.Rect(int(math.Floor(r.X*float64(w)+1e-9)), int(math.Floor(r.Y*float64(h)+1e-9)),
			int(math.Floor((r.X+r.Width)*float64(w)+1e-9)), int(math.Floor((r.Y+r.Height)*float64(h)+1e-9)))
		b = b.Intersect(corrected.Bounds())
		if b.Empty() {
			return nil, invalid("region is empty at image resolution")
		}
		totalPixels += b.Dx() * b.Dy()
		if totalPixels > MaxCropPixels {
			return nil, limit("combined crops exceed 40 megapixels")
		}
		pixelRects[i] = b
	}
	outputBytes := 0
	for _, b := range pixelRects {
		if err := ctx.Err(); err != nil {
			return nil, err
		}
		buf := &boundedBuffer{remaining: min(MaxCropBytes, (MaxOutputBytes-outputBytes)/4*3)}
		if err := jpeg.Encode(buf, corrected.SubImage(b), &jpeg.Options{Quality: 90}); err != nil {
			return nil, err
		}
		encoded := base64.StdEncoding.EncodeToString(buf.Bytes())
		outputBytes += len(encoded)
		if outputBytes > MaxOutputBytes {
			return nil, limit("combined base64 crops exceed 16 MiB")
		}
		// Return actual quantized pixel boundaries rather than a crop that differs
		// silently from the submitted normalized rectangle.
		resp.Regions = append(resp.Regions, Region{
			Rect: Rect{X: float64(b.Min.X) / float64(w), Y: float64(b.Min.Y) / float64(h),
				Width: float64(b.Dx()) / float64(w), Height: float64(b.Dy()) / float64(h)},
			ImageBase64: encoded, Confidence: confidence,
		})
	}
	return resp, nil
}

type boundedBuffer struct {
	bytes.Buffer
	remaining int
}

func (b *boundedBuffer) Write(p []byte) (int, error) {
	if len(p) > b.remaining {
		return 0, limit("JPEG exceeds output budget (10 MiB per crop, 16 MiB combined base64)")
	}
	b.remaining -= len(p)
	return b.Buffer.Write(p)
}

// jpeg.Encode uses WriteByte when available; bound that path as well.
func (b *boundedBuffer) WriteByte(v byte) error {
	if b.remaining <= 0 {
		return limit("JPEG exceeds output budget (10 MiB per crop, 16 MiB combined base64)")
	}
	b.remaining--
	return b.Buffer.WriteByte(v)
}

func correct(ctx context.Context, src image.Image, rotation int, degrees float64) (*image.RGBA, error) {
	sw, sh := src.Bounds().Dx(), src.Bounds().Dy()
	rw, rh := sw, sh
	if rotation == 90 || rotation == 270 {
		rw, rh = sh, sw
	}
	angle := degrees * math.Pi / 180
	sin, cos := math.Sin(angle), math.Cos(angle)
	w, h := rw, rh
	if degrees != 0 {
		w = int(math.Ceil(float64(rw)*cos + float64(rh)*math.Abs(sin)))
		h = int(math.Ceil(float64(rh)*cos + float64(rw)*math.Abs(sin)))
	}
	if !validDimensions(w, h) {
		return nil, limit("corrected canvas exceeds image dimension limits")
	}
	dst := image.NewRGBA(image.Rect(0, 0, w, h))
	draw.Draw(dst, dst.Bounds(), image.NewUniform(color.White), image.Point{}, draw.Src)
	if rotation == 0 && degrees == 0 {
		draw.Draw(dst, dst.Bounds(), src, src.Bounds().Min, draw.Over)
		return dst, nil
	}
	for y := 0; y < h; y++ {
		if y%64 == 0 {
			if err := ctx.Err(); err != nil {
				return nil, err
			}
		}
		for x := 0; x < w; x++ {
			dx, dy := float64(x)+0.5-float64(w)/2, float64(y)+0.5-float64(h)/2
			rx := int(math.Floor(cos*dx + sin*dy + float64(rw)/2))
			ry := int(math.Floor(-sin*dx + cos*dy + float64(rh)/2))
			if rx < 0 || ry < 0 || rx >= rw || ry >= rh {
				continue
			}
			sx, sy := rx, ry
			switch rotation {
			case 90:
				sx, sy = ry, sh-1-rx
			case 180:
				sx, sy = sw-1-rx, sh-1-ry
			case 270:
				sx, sy = sw-1-ry, rx
			}
			r, g, b, a := src.At(sx+src.Bounds().Min.X, sy+src.Bounds().Min.Y).RGBA()
			dst.SetRGBA(x, y, color.RGBA{uint8((r + 65535 - a) >> 8), uint8((g + 65535 - a) >> 8), uint8((b + 65535 - a) >> 8), 255})
		}
	}
	return dst, nil
}

// suggest partitions the entire canvas into full-width bands. It never removes
// margins, columns, or figures; only sufficiently wide completely white gaps
// between substantial content bands qualify as suggested cuts.
func suggest(img *image.RGBA) []Rect {
	w, h := img.Bounds().Dx(), img.Bounds().Dy()
	minGap, minContent := max(12, h*4/100), max(8, h*2/100)
	cuts := []int{0}
	contentRows, gapStart := 0, -1
	for y := 0; y < h; y++ {
		ink := false
		for x := 0; x < w; x++ {
			i := y*img.Stride + x*4
			if img.Pix[i] < 240 || img.Pix[i+1] < 240 || img.Pix[i+2] < 240 {
				ink = true
				break
			}
		}
		if ink {
			if gapStart >= 0 && y-gapStart >= minGap && contentRows >= minContent {
				cuts = append(cuts, (gapStart+y)/2)
				contentRows = 0
			}
			gapStart = -1
			contentRows++
		} else if gapStart < 0 {
			gapStart = y
		}
	}
	if contentRows < minContent && len(cuts) > 1 {
		cuts = cuts[:len(cuts)-1]
	}
	if len(cuts) > MaxRegions {
		return []Rect{{Width: 1, Height: 1}}
	}
	cuts = append(cuts, h)
	rects := make([]Rect, 0, len(cuts)-1)
	for i := 1; i < len(cuts); i++ {
		rects = append(rects, Rect{Y: float64(cuts[i-1]) / float64(h), Width: 1,
			Height: float64(cuts[i]-cuts[i-1]) / float64(h)})
	}
	return rects
}
