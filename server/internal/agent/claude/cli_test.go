package claude

import "testing"

func TestVersionLess(t *testing.T) {
	for _, c := range []struct {
		a, b string
		want bool
	}{
		{"2.1.341", "2.1.355", true},
		{"2.1.9", "2.1.10", true},
		{"2.1.355", "2.1.355", false},
		{"2.2.0", "2.1.999", false},
		{"2.1", "2.1.1", true},
		{"3.0.0", "2.9.9", false},
	} {
		if got := VersionLess(c.a, c.b); got != c.want {
			t.Errorf("VersionLess(%q, %q) = %v, want %v", c.a, c.b, got, c.want)
		}
	}
}
