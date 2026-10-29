package notebookarchive

import (
	"bytes"
	"crypto/sha256"
	"encoding/base64"
	"encoding/hex"
	"encoding/json"
	"fmt"
	"io"
	"sort"
)

const (
	MaxFileBytes     = 48 << 20
	MaxManifestBytes = 3 << 20
	MaxAssetBytes    = 10 << 20
	MaxTotalBytes    = 24 << 20
	MaxAssets        = 512
)

func decode(data []byte) (map[string]any, error) {
	if len(data) > MaxFileBytes {
		return nil, fmt.Errorf("backup exceeds 48 MiB")
	}
	dec := json.NewDecoder(bytes.NewReader(data))
	dec.UseNumber()
	var archive map[string]any
	if err := dec.Decode(&archive); err != nil {
		return nil, fmt.Errorf("invalid backup JSON")
	}
	var extra any
	if dec.Decode(&extra) != io.EOF {
		return nil, fmt.Errorf("backup must contain one JSON object")
	}
	if version, ok := archive["format_version"].(json.Number); !ok || version.String() != "1" {
		return nil, fmt.Errorf("unsupported backup format_version")
	}
	return archive, nil
}

func imageReferences(value any, visit func(string) (string, error)) error {
	switch v := value.(type) {
	case map[string]any:
		for key, child := range v {
			if key == "assets" {
				continue
			}
			if key == "images" || key == "note_images" {
				if child == nil {
					continue
				}
				items, ok := child.([]any)
				if !ok {
					return fmt.Errorf("image references must be arrays")
				}
				for i, item := range items {
					ref, ok := item.(string)
					if !ok || ref == "" || len(ref) > 4096 {
						return fmt.Errorf("invalid image reference")
					}
					next, err := visit(ref)
					if err != nil {
						return err
					}
					items[i] = next
				}
			} else if err := imageReferences(child, visit); err != nil {
				return err
			}
		}
	case []any:
		for _, child := range v {
			if err := imageReferences(child, visit); err != nil {
				return err
			}
		}
	}
	return nil
}

func refs(archive map[string]any) ([]string, error) {
	seen := map[string]bool{}
	err := imageReferences(archive, func(ref string) (string, error) {
		seen[ref] = true
		return ref, nil
	})
	if err != nil {
		return nil, err
	}
	if len(seen) > MaxAssets {
		return nil, fmt.Errorf("backup exceeds 512 distinct image references")
	}
	out := make([]string, 0, len(seen))
	for ref := range seen {
		out = append(out, ref)
	}
	sort.Strings(out)
	return out, nil
}

func Pack(manifest []byte, load func(string) ([]byte, error)) ([]byte, error) {
	if len(manifest) > MaxManifestBytes {
		return nil, fmt.Errorf("backup manifest exceeds 3 MiB")
	}
	archive, err := decode(manifest)
	if err != nil {
		return nil, err
	}
	references, err := refs(archive)
	if err != nil {
		return nil, err
	}
	assets := []any{}
	total := 0
	for _, ref := range references {
		data, err := load(ref)
		if err != nil {
			return nil, fmt.Errorf("cannot embed an image: %w", err)
		}
		total += len(data)
		if len(data) == 0 || len(data) > MaxAssetBytes || total > MaxTotalBytes {
			return nil, fmt.Errorf("image or total image byte limit exceeded")
		}
		hash := sha256.Sum256(data)
		assets = append(assets, map[string]any{
			"reference": ref, "content_base64": base64.StdEncoding.EncodeToString(data),
			"sha256": hex.EncodeToString(hash[:]),
		})
	}
	archive["assets"] = assets
	return json.Marshal(archive)
}

// Unpack verifies the complete package before writing any image.
func Unpack(data []byte, save func(string, []byte) (string, error)) ([]byte, error) {
	archive, err := decode(data)
	if err != nil {
		return nil, err
	}
	references, err := refs(archive)
	if err != nil {
		return nil, err
	}
	rawAssets, present := archive["assets"]
	items, ok := rawAssets.([]any)
	if (present && !ok) || (!present && len(references) != 0) {
		return nil, fmt.Errorf("backup is missing embedded images")
	}
	if len(items) > MaxAssets {
		return nil, fmt.Errorf("too many assets")
	}
	needed := map[string]bool{}
	for _, ref := range references {
		needed[ref] = true
	}
	verified := map[string][]byte{}
	total := 0
	for _, item := range items {
		a, ok := item.(map[string]any)
		if !ok {
			return nil, fmt.Errorf("invalid asset")
		}
		ref, _ := a["reference"].(string)
		encoded, _ := a["content_base64"].(string)
		checksum, _ := a["sha256"].(string)
		if !needed[ref] || verified[ref] != nil || len(encoded) > (MaxAssetBytes+2)/3*4 {
			return nil, fmt.Errorf("unexpected, repeated or oversized asset")
		}
		raw, err := base64.StdEncoding.DecodeString(encoded)
		if err != nil || len(raw) == 0 || len(raw) > MaxAssetBytes {
			return nil, fmt.Errorf("invalid asset content")
		}
		total += len(raw)
		hash := sha256.Sum256(raw)
		if total > MaxTotalBytes || hex.EncodeToString(hash[:]) != checksum {
			return nil, fmt.Errorf("image checksum mismatch or total image byte limit exceeded")
		}
		verified[ref] = raw
	}
	if len(verified) != len(references) {
		return nil, fmt.Errorf("backup is missing embedded images")
	}
	delete(archive, "assets")
	manifest, err := json.Marshal(archive)
	if err != nil || len(manifest) > MaxManifestBytes {
		return nil, fmt.Errorf("backup manifest exceeds 3 MiB")
	}
	replacements := map[string]string{}
	for _, ref := range references {
		next, err := save(ref, verified[ref])
		if err != nil {
			return nil, err
		}
		replacements[ref] = next
	}
	if err := imageReferences(archive, func(ref string) (string, error) { return replacements[ref], nil }); err != nil {
		return nil, err
	}
	return json.Marshal(archive)
}
