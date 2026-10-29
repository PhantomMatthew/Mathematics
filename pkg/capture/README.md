# Assisted sheet capture

The gateway registers `POST /captures/segment` through
`s.registerCaptureRoutes()`. It uses the existing verified caller identity;
`X-User-Id` alone is accepted only in development mode.

```json
{
  "image_base64": "<plain standard-base64 JPEG or PNG bytes>",
  "rotation": 90,
  "deskew_degrees": -2.5,
  "auto_split": true,
  "regions": [{"x": 0, "y": 0, "width": 1, "height": 0.5}]
}
```

Only `image_base64` is necessary. Rotation defaults to zero and accepts
0/90/180/270; optional deskew defaults to zero and accepts finite -15…15 degrees.
Both are clockwise. Deskew uses nearest-neighbor sampling and expands a white
canvas rather than clipping corners. There is no automatic angle estimation or
EXIF-orientation correction; clients must specify their intended rotation.

Manual regions override automatic splitting and retain caller order. Every
manual region requires finite numeric `x`, `y`, `width`, and `height`, normalized
to the **corrected canvas**, wholly in bounds with a nonempty pixel crop.
Coordinates are quantized to pixels; response coordinates describe actual crops.
Without regions, `auto_split: true` suggests conservative full-width whitespace
bands, ordered top-to-bottom. Every image row remains in a band, including
figures and margins. This is not semantic question recognition: figures may need
manual merging with their question. Uncertain/blank layouts fall back to the
full page with a warning. Without automatic splitting or manual regions, the
full page is returned.

The response contains `width`, `height`, `rotation`, `deskew_degrees`, `regions`,
`needs_review: true`, and a `warnings` array. Each region contains normalized
geometry, plain base64 JPEG bytes (quality 90), and `confidence`. Confidence is
0.65 for automatic layout suggestions and zero when no automatic confidence is
estimated (manual/full-page fallback); it never represents OCR correctness.

## Limits

- Request body: 17 MiB, enforced even without Content-Length.
- Decoded compressed input: 10 MiB; JPEG/PNG only (matching existing uploads).
- Input and corrected canvas: 20,000,000 pixels and 20,000 pixels per side.
- At most 20 regions, rejected during JSON decoding before allocating an
  unbounded rectangle array.
- Combined crop work: 40,000,000 pixels, including overlapping manual crops.
- Each output JPEG: 10 MiB (matching existing uploads). Combined output base64
  JPEG strings: 16 MiB, plus small JSON metadata.
- One active preview per gateway process; excess requests return 429
  `CAPTURE_BUSY` with `Retry-After: 1`.

Malformed input returns standard 400 `BAD_REQUEST`; size/pixel/count budgets
return 413 `CAPTURE_TOO_LARGE`; authentication failures return 401. Errors use
the gateway's standard `code`, `message`, `request_id` shape. Successful responses
are marked `Cache-Control: no-store`. Unknown JSON fields and URL/data-URI input
are rejected. There are no outbound requests, persistence, uploads, or OCR calls.

The UI must require confirmation. Clients separately retain/upload the original
and use the existing upload/create/OCR pipeline after confirmation, attaching
the **crop first, original second**. This endpoint neither modifies that pipeline
nor enforces confirmation in downstream create endpoints.
