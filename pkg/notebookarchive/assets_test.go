package notebookarchive

import (
	"bytes"
	"encoding/json"
	"testing"
)

func TestArchiveEmbedsAndRestoresImagesWithoutLosingIntegerIDs(t *testing.T) {
	manifest := []byte(`{"format_version":1,"mistakes":[{"kp_ids":[9007199254740993],"content":{"images":["owned/x.png"]},"original_content":{"images":["owned/x.png"]}}]}`)
	loads := 0
	packed, err := Pack(manifest, func(ref string) ([]byte, error) {
		loads++
		return []byte("image-bytes"), nil
	})
	if err != nil || loads != 1 {
		t.Fatalf("deduplicated packaging: %s %v", packed, err)
	}
	saves := 0
	restored, err := Unpack(packed, func(ref string, data []byte) (string, error) {
		saves++
		if !bytes.Equal(data, []byte("image-bytes")) {
			t.Fatal("image bytes changed")
		}
		return "restored/x.png", nil
	})
	if err != nil || saves != 1 || !bytes.Contains(restored, []byte("9007199254740993")) || bytes.Contains(restored, []byte("owned/x.png")) {
		t.Fatalf("roundtrip: %s %v", restored, err)
	}
}

func TestArchiveRejectsMissingOrTamperedAssetsBeforeWrites(t *testing.T) {
	packed, err := Pack([]byte(`{"format_version":1,"mistakes":[{"content":{"images":["x.png"]}}]}`), func(string) ([]byte, error) {
		return []byte("image"), nil
	})
	if err != nil {
		t.Fatal(err)
	}
	var archive map[string]any
	if err := json.Unmarshal(packed, &archive); err != nil {
		t.Fatal(err)
	}
	archive["assets"].([]any)[0].(map[string]any)["sha256"] = "tampered"
	tampered, _ := json.Marshal(archive)
	for _, input := range [][]byte{tampered, []byte(`{"format_version":1,"mistakes":[{"content":{"images":["x.png"]}}]}`), []byte(`{"format_version":2}`)} {
		called := false
		_, err := Unpack(input, func(string, []byte) (string, error) { called = true; return "", nil })
		if err == nil || called {
			t.Fatalf("must reject before write: %s %v", input, err)
		}
	}
}
