package content

import (
	"context"
	"errors"
	"net/url"
	"strings"
	"unicode/utf8"

	"github.com/jackc/pgx/v5"
	"google.golang.org/grpc/codes"
	"google.golang.org/grpc/status"
)

const MnemonicPurposeVersion = "learning_mnemonic_v1"

type MnemonicLine struct {
	Text           string   `json:"text"`
	Meaning        string   `json:"meaning"`
	FormulaAnchors []string `json:"formula_anchors,omitempty"`
}

type MnemonicRecallCard struct {
	Kind   string `json:"kind"`
	Cue    string `json:"cue"`
	Answer string `json:"answer"`
}

type MnemonicSourceContext struct {
	CatalogVersion int64    `json:"catalog_version"`
	KpCode         string   `json:"kp_code"`
	Formulas       []string `json:"formulas"`
}

type MnemonicAIAssistance struct {
	PurposeVersion string `json:"purpose_version"`
	Provider       string `json:"provider"`
	Model          string `json:"model"`
	Degraded       bool   `json:"degraded"`
	Mock           bool   `json:"mock"`
}

type MnemonicBody struct {
	Title         string                `json:"title"`
	Strategy      string                `json:"strategy"`
	Lines         []MnemonicLine        `json:"lines"`
	Cautions      []string              `json:"cautions"`
	RecallCards   []MnemonicRecallCard  `json:"recall_cards"`
	SourceContext MnemonicSourceContext `json:"source_context"`
	AIAssistance  *MnemonicAIAssistance `json:"ai_assistance,omitempty"`
}

func mnemonicText(value string, max int, required bool) bool {
	if required && strings.TrimSpace(value) == "" {
		return false
	}
	return utf8.ValidString(value) && utf8.RuneCountInString(value) <= max
}

func validateMnemonicBody(body *MnemonicBody) error {
	if body == nil || !mnemonicText(body.Title, 160, true) {
		return status.Error(codes.InvalidArgument, "MNEMONIC_TITLE_REQUIRED")
	}
	switch body.Strategy {
	case "rhyme", "chunking", "comparison", "story", "association":
	default:
		return status.Error(codes.InvalidArgument, "MNEMONIC_STRATEGY_INVALID")
	}
	if len(body.Lines) < 1 || len(body.Lines) > 8 {
		return status.Error(codes.InvalidArgument, "MNEMONIC_LINES_INVALID")
	}
	allowedFormulas := map[string]bool{}
	if len(body.SourceContext.Formulas) > 30 || body.SourceContext.CatalogVersion < 0 ||
		!mnemonicText(body.SourceContext.KpCode, 100, true) {
		return status.Error(codes.InvalidArgument, "MNEMONIC_SOURCE_CONTEXT_INVALID")
	}
	for _, formula := range body.SourceContext.Formulas {
		if !mnemonicText(formula, 4000, true) || allowedFormulas[formula] {
			return status.Error(codes.InvalidArgument, "MNEMONIC_SOURCE_CONTEXT_INVALID")
		}
		allowedFormulas[formula] = true
	}
	for _, line := range body.Lines {
		if !mnemonicText(line.Text, 300, true) || !mnemonicText(line.Meaning, 2000, true) || len(line.FormulaAnchors) > 10 {
			return status.Error(codes.InvalidArgument, "MNEMONIC_LINE_INVALID")
		}
		for _, anchor := range line.FormulaAnchors {
			if !allowedFormulas[anchor] {
				return status.Error(codes.InvalidArgument, "MNEMONIC_FORMULA_ANCHOR_INVALID")
			}
		}
	}
	if len(body.Cautions) > 8 {
		return status.Error(codes.InvalidArgument, "MNEMONIC_CAUTIONS_INVALID")
	}
	for _, caution := range body.Cautions {
		if !mnemonicText(caution, 1000, true) {
			return status.Error(codes.InvalidArgument, "MNEMONIC_CAUTIONS_INVALID")
		}
	}
	if len(body.RecallCards) < 1 || len(body.RecallCards) > 6 {
		return status.Error(codes.InvalidArgument, "MNEMONIC_RECALL_CARDS_INVALID")
	}
	for _, card := range body.RecallCards {
		switch card.Kind {
		case "cue", "complete", "reconstruct", "apply":
		default:
			return status.Error(codes.InvalidArgument, "MNEMONIC_RECALL_CARDS_INVALID")
		}
		if !mnemonicText(card.Cue, 4000, true) || !mnemonicText(card.Answer, 4000, true) {
			return status.Error(codes.InvalidArgument, "MNEMONIC_RECALL_CARDS_INVALID")
		}
	}
	if body.AIAssistance != nil {
		ai := body.AIAssistance
		if ai.PurposeVersion != MnemonicPurposeVersion || !mnemonicText(ai.Provider, 200, true) || !mnemonicText(ai.Model, 200, true) {
			return status.Error(codes.InvalidArgument, "MNEMONIC_PROVENANCE_INVALID")
		}
	}
	return nil
}

func validateMnemonicContribution(body contentBody) error {
	if err := validateMnemonicBody(body.Mnemonic); err != nil {
		return err
	}
	if !mnemonicText(body.SourceTitle, 200, true) || !mnemonicText(body.ChangeNote, 2000, false) {
		return status.Error(codes.InvalidArgument, "CONTENT_TITLE_AND_SOURCE_REQUIRED")
	}
	switch body.License {
	case "original", "cc_by", "cc_by_sa", "permission", "public_domain":
	default:
		return status.Error(codes.InvalidArgument, "MNEMONIC_LICENSE_REQUIRED")
	}
	if body.SourceURL != "" {
		u, err := url.Parse(body.SourceURL)
		if err != nil || (u.Scheme != "https" && u.Scheme != "http") || u.Hostname() == "" || u.User != nil || len(body.SourceURL) > 2048 {
			return status.Error(codes.InvalidArgument, "CONTENT_INVALID_SOURCE_URL")
		}
	}
	return nil
}

func validateMnemonicKp(ctx context.Context, tx pgx.Tx, kpID int64, body *MnemonicBody) error {
	var code string
	err := tx.QueryRow(ctx, `SELECT code FROM knowledge_points WHERE id=$1 AND level=3 AND NOT deprecated`, kpID).Scan(&code)
	if errors.Is(err, pgx.ErrNoRows) {
		return status.Error(codes.InvalidArgument, "CONTENT_ACTIVE_LEAF_REQUIRED")
	}
	if err != nil {
		return err
	}
	if body == nil || body.SourceContext.KpCode != code {
		return status.Error(codes.InvalidArgument, "MNEMONIC_SOURCE_KP_MISMATCH")
	}
	return nil
}
