package content

import "testing"

func validMnemonicBody() *MnemonicBody {
	return &MnemonicBody{
		Title: "诱导公式助记", Strategy: "rhyme",
		Lines: []MnemonicLine{{
			Text: "奇变偶不变", Meaning: "解释函数名变化的条件", FormulaAnchors: []string{"\\sin(x)"},
		}},
		Cautions: []string{"还要判断原函数符号"},
		RecallCards: []MnemonicRecallCard{{
			Kind: "reconstruct", Cue: "补全公式", Answer: "\\cos(x)",
		}},
		SourceContext: MnemonicSourceContext{CatalogVersion: 3, KpCode: "math.senior.test", Formulas: []string{"\\sin(x)"}},
		AIAssistance: &MnemonicAIAssistance{
			PurposeVersion: MnemonicPurposeVersion, Provider: "mock", Model: "mock-text", Mock: true,
		},
	}
}

func TestValidateMnemonicBody(t *testing.T) {
	body := validMnemonicBody()
	contribution := contentBody{Mnemonic: body, SourceTitle: "原创整理", License: "original"}
	if err := validateContentBody(contribution); err != nil {
		t.Fatal(err)
	}
	body.Lines[0].FormulaAnchors[0] = "\\tan(x)"
	if err := validateContentBody(contribution); err == nil {
		t.Fatal("unknown formula anchor accepted")
	}
	body = validMnemonicBody()
	body.SourceContext.KpCode = ""
	contribution.Mnemonic = body
	if err := validateContentBody(contribution); err == nil {
		t.Fatal("missing source knowledge point accepted")
	}
	body = validMnemonicBody()
	body.AIAssistance.PurposeVersion = "other"
	contribution.Mnemonic = body
	if err := validateContentBody(contribution); err == nil {
		t.Fatal("invalid AI provenance accepted")
	}
	body = validMnemonicBody()
	body.RecallCards = nil
	contribution.Mnemonic = body
	if err := validateContentBody(contribution); err == nil {
		t.Fatal("missing recall cards accepted")
	}
}
