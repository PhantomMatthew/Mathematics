package capture

import (
	"bytes"
	"context"
	"encoding/base64"
	"encoding/binary"
	"errors"
	"hash/crc32"
	"image"
	"image/color"
	"image/draw"
	"image/jpeg"
	"image/png"
	"math"
	"strings"
	"testing"
)

func sheet(w, h int) *image.RGBA {
	m := image.NewRGBA(image.Rect(0, 0, w, h))
	draw.Draw(m, m.Bounds(), image.NewUniform(color.White), image.Point{}, draw.Src)
	return m
}

func encoded(t *testing.T, m image.Image) string {
	t.Helper()
	var b bytes.Buffer
	if err := png.Encode(&b, m); err != nil {
		t.Fatal(err)
	}
	return base64.StdEncoding.EncodeToString(b.Bytes())
}

func segment(t *testing.T, r Request) *Response {
	t.Helper()
	resp, err := Segment(context.Background(), r)
	if err != nil {
		t.Fatal(err)
	}
	if !resp.NeedsReview || resp.Warnings == nil {
		t.Fatal("preview must require confirmation and return warnings array")
	}
	return resp
}

func crop(t *testing.T, r Region) image.Image {
	t.Helper()
	b, err := base64.StdEncoding.DecodeString(r.ImageBase64)
	if err != nil {
		t.Fatal(err)
	}
	m, err := jpeg.Decode(bytes.NewReader(b))
	if err != nil {
		t.Fatal(err)
	}
	return m
}

func TestRotationAndManualOrdering(t *testing.T) {
	m := sheet(80, 40)
	draw.Draw(m, image.Rect(0, 0, 40, 40), image.NewUniform(color.Black), image.Point{}, draw.Src)
	for _, rotation := range []int{0, 90, 180, 270} {
		resp := segment(t, Request{ImageBase64: encoded(t, m), Rotation: rotation})
		w, h := 80, 40
		if rotation == 90 || rotation == 270 {
			w, h = h, w
		}
		if resp.Width != w || resp.Height != h || resp.Rotation != rotation {
			t.Fatalf("rotation %d dimensions: %+v", rotation, resp)
		}
		c := crop(t, resp.Regions[0])
		r, _, _, _ := c.At(5, 5).RGBA()
		if (rotation == 0 || rotation == 90) != (r < 10000) {
			t.Fatalf("rotation %d mapped top-left incorrectly", rotation)
		}
	}
	resp := segment(t, Request{ImageBase64: encoded(t, m), AutoSplit: true, Regions: []Rect{
		{X: 0.5, Width: 0.5, Height: 1}, {Width: 0.5, Height: 1},
	}})
	if len(resp.Regions) != 2 || resp.Regions[0].X != 0.5 || resp.Regions[1].X != 0 {
		t.Fatal("manual regions must override auto and preserve order")
	}
	for i, region := range resp.Regions {
		c := crop(t, region)
		r, _, _, _ := c.At(10, 10).RGBA()
		if c.Bounds().Dx() != 40 || (i == 0) != (r > 50000) {
			t.Fatal("manual crop pixels or order incorrect")
		}
	}
}

func TestWhitespaceBandsKeepFigureAndEntireCanvas(t *testing.T) {
	m := sheet(200, 300)
	draw.Draw(m, image.Rect(12, 20, 130, 75), image.NewUniform(color.Black), image.Point{}, draw.Src)
	// A figure beside the lower text must remain in the full-width band.
	draw.Draw(m, image.Rect(12, 180, 95, 235), image.NewUniform(color.Black), image.Point{}, draw.Src)
	draw.Draw(m, image.Rect(150, 175, 195, 250), image.NewUniform(color.RGBA{20, 20, 160, 255}), image.Point{}, draw.Src)
	resp := segment(t, Request{ImageBase64: encoded(t, m), AutoSplit: true})
	if len(resp.Regions) != 2 {
		t.Fatalf("expected two conservative bands, got %d", len(resp.Regions))
	}
	totalHeight := 0
	for _, r := range resp.Regions {
		c := crop(t, r)
		if r.X != 0 || r.Width != 1 || r.Confidence <= 0 || r.Confidence >= 1 {
			t.Fatal("suggestions must be full-width with non-OCR confidence")
		}
		totalHeight += c.Bounds().Dy()
	}
	if totalHeight != resp.Height {
		t.Fatal("bands discarded or duplicated image rows")
	}
	second := resp.Regions[1]
	c := crop(t, second)
	r, _, b, _ := c.At(170, 200-int(math.Round(second.Y*300))).RGBA()
	if b <= r || r > 20000 {
		t.Fatal("figure was lost from suggested crop")
	}
}

func TestBlankAndUncertainFallback(t *testing.T) {
	for _, auto := range []bool{false, true} {
		resp := segment(t, Request{ImageBase64: encoded(t, sheet(30, 40)), AutoSplit: auto})
		if len(resp.Regions) != 1 || resp.Regions[0].Width != 1 || resp.Regions[0].Height != 1 ||
			resp.Regions[0].Confidence != 0 || len(resp.Warnings) < 2 {
			t.Fatal("blank page requires full-frame fallback and warning")
		}
	}
}

func TestFractionalRegionEndingAtImageBoundary(t *testing.T) {
	resp := segment(t, Request{ImageBase64: encoded(t, sheet(100, 100)),
		Regions: []Rect{{X: 0.1, Y: 0.1, Width: 0.9, Height: 0.9}}})
	c := crop(t, resp.Regions[0])
	if c.Bounds().Dx() != 90 || c.Bounds().Dy() != 90 {
		t.Fatal("fractional region ending at image edge was truncated")
	}
}

func TestDeskewExpandsAndFlattensAlpha(t *testing.T) {
	m := image.NewNRGBA(image.Rect(0, 0, 100, 60))
	draw.Draw(m, image.Rect(0, 0, 100, 5), image.NewUniform(color.Black), image.Point{}, draw.Src)
	resp := segment(t, Request{ImageBase64: encoded(t, m), DeskewDegrees: 10})
	if resp.Width <= 100 || resp.Height <= 60 || resp.DeskewDegrees != 10 {
		t.Fatal("deskew should expand rather than clip the original")
	}
	c := crop(t, resp.Regions[0])
	r, _, _, _ := c.At(c.Bounds().Dx()/2, c.Bounds().Dy()/2).RGBA()
	if r < 60000 {
		t.Fatal("transparent pixels must flatten to white")
	}
}

func TestInvalidInputAndLimits(t *testing.T) {
	img := encoded(t, sheet(10, 10))
	for name, req := range map[string]Request{
		"url":       {ImageBase64: "https://example.invalid/sheet.png"},
		"data URI":  {ImageBase64: "data:image/png;base64," + img},
		"malformed": {ImageBase64: "bm90IGFuIGltYWdl"},
		"rotation":  {ImageBase64: img, Rotation: 1},
		"deskew":    {ImageBase64: img, DeskewDegrees: 16},
		"nan":       {ImageBase64: img, DeskewDegrees: math.NaN()},
		"infinite":  {ImageBase64: img, Regions: []Rect{{Width: math.Inf(1), Height: 1}}},
		"negative":  {ImageBase64: img, Regions: []Rect{{X: -0.1, Width: 1, Height: 1}}},
		"outside":   {ImageBase64: img, Regions: []Rect{{X: 0.5, Width: 0.6, Height: 1}}},
		"empty":     {ImageBase64: img, Regions: []Rect{{Width: 0, Height: 1}}},
		"subpixel":  {ImageBase64: img, Regions: []Rect{{Width: 0.001, Height: 0.001}}},
	} {
		t.Run(name, func(t *testing.T) {
			if _, err := Segment(context.Background(), req); !errors.Is(err, ErrInvalid) {
				t.Fatalf("expected invalid, got %v", err)
			}
		})
	}
	tooMany := make([]Rect, MaxRegions+1)
	if _, err := Segment(context.Background(), Request{ImageBase64: img, Regions: tooMany}); !errors.Is(err, ErrLimit) {
		t.Fatalf("region count limit: %v", err)
	}
	if _, err := Segment(context.Background(), Request{ImageBase64: strings.Repeat("A", base64.StdEncoding.EncodedLen(MaxImageBytes)+1)}); !errors.Is(err, ErrLimit) {
		t.Fatalf("input bytes limit: %v", err)
	}
	for _, dimensions := range [][2]uint32{{5000, 5000}, {0x7fffffff, 0x7fffffff}, {20001, 1}} {
		var b bytes.Buffer
		b.WriteString("\x89PNG\r\n\x1a\n")
		_ = binary.Write(&b, binary.BigEndian, uint32(13))
		chunk := make([]byte, 17)
		copy(chunk, "IHDR")
		binary.BigEndian.PutUint32(chunk[4:], dimensions[0])
		binary.BigEndian.PutUint32(chunk[8:], dimensions[1])
		chunk[12], chunk[13] = 8, 2
		b.Write(chunk)
		_ = binary.Write(&b, binary.BigEndian, crc32.ChecksumIEEE(chunk))
		_, err := Segment(context.Background(), Request{ImageBase64: base64.StdEncoding.EncodeToString(b.Bytes())})
		if !errors.Is(err, ErrLimit) && !(dimensions[0] == 0x7fffffff && errors.Is(err, ErrInvalid)) {
			t.Fatalf("unsafe dimensions %v: %v", dimensions, err)
		}
	}
	regions := make([]Rect, 20)
	for i := range regions {
		regions[i] = Rect{Width: 1, Height: 1}
	}
	if _, err := Segment(context.Background(), Request{ImageBase64: encoded(t, sheet(1500, 1500)), Regions: regions}); !errors.Is(err, ErrLimit) {
		t.Fatalf("combined crop pixel limit: %v", err)
	}
}

func TestBoundedJPEGAndCancellation(t *testing.T) {
	b := &boundedBuffer{remaining: 25}
	if err := jpeg.Encode(b, sheet(100, 100), nil); !errors.Is(err, ErrLimit) || b.Len() > 25 {
		t.Fatalf("JPEG writer exceeded budget: bytes=%d error=%v", b.Len(), err)
	}
	ctx, cancel := context.WithCancel(context.Background())
	cancel()
	if _, err := Segment(ctx, Request{ImageBase64: encoded(t, sheet(10, 10))}); !errors.Is(err, context.Canceled) {
		t.Fatalf("cancellation: %v", err)
	}
}
