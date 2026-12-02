package {{GO_PACKAGE}}

import "testing"

func TestGreet(t *testing.T) {
	got := Greet("world")
	want := "Hello from {{PROJECT_NAME}}, world!"
	if got != want {
		t.Fatalf("Greet() = %q, want %q", got, want)
	}
}
