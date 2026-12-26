package learningai

import (
	"encoding/json"
	"testing"
)

func validMnemonicOutput() MnemonicOutput {
	return MnemonicOutput{
		SourceTitle: "原创整理", License: "original",
		Mnemonic: MnemonicBody{
			Title: "平方差助记", Strategy: "rhyme",
			Lines:         []MnemonicLine{{Text: "平方差，和乘差", Meaning: "两数平方的差等于和与差的乘积", FormulaAnchors: []string{"a^2-b^2=(a+b)(a-b)"}}},
			Cautions:      []string{"注意两项的位置"},
			RecallCards:   []MnemonicRecallCard{{Kind: "reconstruct", Cue: "写出平方差公式", Answer: "a^2-b^2=(a+b)(a-b)"}},
			SourceContext: MnemonicSourceContext{CatalogVersion: 7, KpCode: "math.test", Formulas: []string{"a^2-b^2=(a+b)(a-b)"}},
		},
	}
}

func TestParseMnemonic(t *testing.T) {
	context := MnemonicContext{Strategy: "rhyme", CatalogVersion: 7, KpCode: "math.test", Formulas: []string{"a^2-b^2=(a+b)(a-b)"}}
	out := validMnemonicOutput()
	raw, _ := json.Marshal(out)
	if _, err := ParseMnemonic(raw, context); err != nil {
		t.Fatal(err)
	}
	out.Mnemonic.Lines[0].FormulaAnchors[0] = "a^2+b^2"
	raw, _ = json.Marshal(out)
	if _, err := ParseMnemonic(raw, context); err == nil {
		t.Fatal("unknown formula anchor accepted")
	}
	out = validMnemonicOutput()
	out.Mnemonic.SourceContext.KpCode = "forged"
	raw, _ = json.Marshal(out)
	if _, err := ParseMnemonic(raw, context); err == nil {
		t.Fatal("forged source context accepted")
	}
	out = validMnemonicOutput()
	contribution := MnemonicContributionJSON(out, map[string]any{"provider": "mock", "model": "mock-text", "mock": true})
	var decoded map[string]any
	if json.Unmarshal(contribution, &decoded) != nil || decoded["mnemonic"] == nil || decoded["source_title"] != "原创整理" {
		t.Fatalf("invalid contribution: %s", contribution)
	}
}
