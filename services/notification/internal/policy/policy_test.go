package policy

import (
	"errors"
	"testing"
	"time"

	"github.com/phantommatthew/mathematics/pkg/eventbus"
)

func mustQuiet(t *testing.T, start, end, tz string) *QuietHours {
	t.Helper()
	q, err := NewQuietHours(start, end, tz)
	if err != nil {
		t.Fatalf("NewQuietHours(%s,%s,%s): %v", start, end, tz, err)
	}
	return q
}

func at(t *testing.T, tz, layout, v string) time.Time {
	t.Helper()
	loc, err := time.LoadLocation(tz)
	if err != nil {
		t.Fatal(err)
	}
	ts, err := time.ParseInLocation(layout, v, loc)
	if err != nil {
		t.Fatal(err)
	}
	return ts
}

const lay = "2006-01-02 15:04"

func TestInQuietSameDayAndCrossMidnight(t *testing.T) {
	cross := mustQuiet(t, "22:00", "07:00", "Asia/Shanghai")
	same := mustQuiet(t, "12:00", "14:00", "Asia/Shanghai")
	cases := []struct {
		name    string
		q       *QuietHours
		now     string
		in      bool
		wantEnd string
	}{
		{"cross 23:30 in, ends next day", cross, "2026-03-10 23:30", true, "2026-03-11 07:00"},
		{"cross 00:00 in, ends same day", cross, "2026-03-11 00:00", true, "2026-03-11 07:00"},
		{"cross 06:59 in", cross, "2026-03-11 06:59", true, "2026-03-11 07:00"},
		{"cross 07:00 out (end exclusive)", cross, "2026-03-11 07:00", false, ""},
		{"cross 21:59 out", cross, "2026-03-10 21:59", false, ""},
		{"cross 22:00 in (start inclusive)", cross, "2026-03-10 22:00", true, "2026-03-11 07:00"},
		{"same 12:00 in", same, "2026-03-10 12:00", true, "2026-03-10 14:00"},
		{"same 14:00 out", same, "2026-03-10 14:00", false, ""},
		{"same 11:59 out", same, "2026-03-10 11:59", false, ""},
	}
	for _, c := range cases {
		in, end := c.q.InQuiet(at(t, "Asia/Shanghai", lay, c.now))
		if in != c.in {
			t.Errorf("%s: in=%v want %v", c.name, in, c.in)
			continue
		}
		if in && !end.Equal(at(t, "Asia/Shanghai", lay, c.wantEnd)) {
			t.Errorf("%s: end=%v want %s", c.name, end, c.wantEnd)
		}
	}
}

func TestInQuietUsesUserTimezoneNotServerZone(t *testing.T) {
	q := mustQuiet(t, "22:00", "07:00", "America/New_York")
	// 2026-01-15 03:00Z = 22:00 纽约（冬令时 UTC-5）：在免打扰内
	now := time.Date(2026, 1, 15, 3, 0, 0, 0, time.UTC)
	in, end := q.InQuiet(now)
	if !in || !end.Equal(time.Date(2026, 1, 15, 12, 0, 0, 0, time.UTC)) {
		t.Fatalf("in=%v end=%v", in, end)
	}
	// 同一 UTC 时刻在上海是 11:00，对上海时段 22-07 不在内
	if in, _ := mustQuiet(t, "22:00", "07:00", "Asia/Shanghai").InQuiet(now); in {
		t.Fatal("Shanghai 11:00 must not be quiet")
	}
}

func TestInQuietDSTEndInstant(t *testing.T) {
	// 美国 2026-03-08 02:00 夏令时开始：免打扰 22:00-07:00 的结束时刻应为当地 07:00（UTC-4）
	q := mustQuiet(t, "22:00", "07:00", "America/New_York")
	now := at(t, "America/New_York", lay, "2026-03-07 23:00")
	in, end := q.InQuiet(now)
	if !in {
		t.Fatal("should be quiet")
	}
	if want := time.Date(2026, 3, 8, 11, 0, 0, 0, time.UTC); !end.Equal(want) {
		t.Fatalf("end=%v want %v", end.UTC(), want)
	}
}

func TestNewQuietHoursValidation(t *testing.T) {
	cases := []struct {
		s, e, tz, code string
	}{
		{"22:00", "07:00", "Asia/Shanghai", ""},
		{"00:00", "23:59", "UTC", ""},
		{"24:00", "07:00", "UTC", ErrInvalidQuietTime},
		{"9:00", "07:00", "UTC", ErrInvalidQuietTime},
		{"22:60", "07:00", "UTC", ErrInvalidQuietTime},
		{"22:00", "7am", "UTC", ErrInvalidQuietTime},
		{"22:00", "07:00", "Mars/Olympus", ErrInvalidQuietTimezone},
		{"22:00", "07:00", "Local", ErrInvalidQuietTimezone},
		{"22:00", "07:00", " UTC", ErrInvalidQuietTimezone},
		{"08:00", "08:00", "UTC", ErrInvalidQuietHours},
		{"", "08:00", "UTC", ErrInvalidQuietHours},
		{"22:00", "07:00", "", ErrInvalidQuietHours},
	}
	for _, c := range cases {
		_, err := NewQuietHours(c.s, c.e, c.tz)
		var ve *ValidationError
		switch {
		case c.code == "" && err != nil:
			t.Errorf("%v: unexpected %v", c, err)
		case c.code != "" && (!errors.As(err, &ve) || ve.Code != c.code):
			t.Errorf("%v: err=%v want code %s", c, err, c.code)
		}
	}
}

func TestNewPrefsCategoryWhitelistAndDefaults(t *testing.T) {
	p, err := NewPrefs(map[string]bool{"review": false}, nil)
	if err != nil {
		t.Fatal(err)
	}
	if p.Enabled[CategoryReview] || !p.Enabled[CategoryAssignment] || !p.Enabled[CategorySystem] {
		t.Fatalf("enabled = %v", p.Enabled)
	}
	_, err = NewPrefs(map[string]bool{"marketing": true}, nil)
	var ve *ValidationError
	if !errors.As(err, &ve) || ve.Code != ErrInvalidCategory {
		t.Fatalf("err = %v", err)
	}
}

func TestCategoryOf(t *testing.T) {
	cases := map[string]Category{
		TypeReviewReminder:                 CategoryReview,
		eventbus.TopicAssignmentAssigned:   CategoryAssignment,
		eventbus.TopicAssignmentDueSoon:    CategoryAssignment,
		eventbus.TopicAssignmentDueSummary: CategoryAssignment,
		eventbus.TopicMistakeRecognized:    CategorySystem,
		eventbus.TopicGenerationCompleted:  CategorySystem,
		"something.new":                    CategorySystem,
		"":                                 CategorySystem,
	}
	for in, want := range cases {
		if got := CategoryOf(in); got != want {
			t.Errorf("CategoryOf(%q) = %s want %s", in, got, want)
		}
	}
}

func TestDecide(t *testing.T) {
	quiet := mustQuiet(t, "22:00", "07:00", "Asia/Shanghai")
	night := at(t, "Asia/Shanghai", lay, "2026-03-10 23:00")
	day := at(t, "Asia/Shanghai", lay, "2026-03-10 12:00")
	wantEnd := at(t, "Asia/Shanghai", lay, "2026-03-11 07:00")

	t.Run("defaults send everything", func(t *testing.T) {
		for _, c := range AllCategories {
			if d := Default().Decide(c, night, time.Time{}); d.Action != Send {
				t.Fatalf("%s: %+v", c, d)
			}
		}
	})
	t.Run("category off drops, even outside quiet hours", func(t *testing.T) {
		p, _ := NewPrefs(map[string]bool{"assignment": false}, quiet)
		d := p.Decide(CategoryAssignment, day, time.Time{})
		if d.Action != Drop || d.Reason != ReasonCategoryDisabled {
			t.Fatalf("%+v", d)
		}
		if p.Decide(CategoryReview, day, time.Time{}).Action != Send {
			t.Fatal("other categories unaffected")
		}
	})
	t.Run("category off wins over quiet defer", func(t *testing.T) {
		p, _ := NewPrefs(map[string]bool{"review": false}, quiet)
		if d := p.Decide(CategoryReview, night, time.Time{}); d.Action != Drop || d.Reason != ReasonCategoryDisabled {
			t.Fatalf("%+v", d)
		}
	})
	p, _ := NewPrefs(nil, quiet)
	t.Run("outside quiet sends", func(t *testing.T) {
		if d := p.Decide(CategoryReview, day, time.Time{}); d.Action != Send {
			t.Fatalf("%+v", d)
		}
	})
	t.Run("system dropped in quiet", func(t *testing.T) {
		if d := p.Decide(CategorySystem, night, time.Time{}); d.Action != Drop || d.Reason != ReasonQuietHours {
			t.Fatalf("%+v", d)
		}
	})
	t.Run("review and assignment deferred to end", func(t *testing.T) {
		for _, c := range []Category{CategoryReview, CategoryAssignment} {
			d := p.Decide(c, night, time.Time{})
			if d.Action != Defer || !d.DeliverAt.Equal(wantEnd) {
				t.Fatalf("%s: %+v", c, d)
			}
		}
	})
	t.Run("deferred past expires_at is dropped", func(t *testing.T) {
		d := p.Decide(CategoryAssignment, night, wantEnd) // 恰好等于结束时刻也视为已过期
		if d.Action != Drop || d.Reason != ReasonQuietExpired {
			t.Fatalf("equal: %+v", d)
		}
		d = p.Decide(CategoryAssignment, night, wantEnd.Add(-time.Minute))
		if d.Action != Drop || d.Reason != ReasonQuietExpired {
			t.Fatalf("before: %+v", d)
		}
	})
	t.Run("deferred before expires_at is kept", func(t *testing.T) {
		d := p.Decide(CategoryAssignment, night, wantEnd.Add(time.Minute))
		if d.Action != Defer {
			t.Fatalf("%+v", d)
		}
	})
	t.Run("expires_at irrelevant outside quiet", func(t *testing.T) {
		if d := p.Decide(CategoryAssignment, day, day.Add(time.Hour)); d.Action != Send {
			t.Fatalf("%+v", d)
		}
	})
}
