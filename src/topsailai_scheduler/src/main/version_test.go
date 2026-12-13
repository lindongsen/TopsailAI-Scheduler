package main

import (
	"encoding/json"
	"strings"
	"testing"
)

// TestVersionRequestRecognisesEverySpelling verifies both spellings ask for the
// version.
//
// The contract requires -v and --version to answer identically, so a spelling
// that is not recognised is a missing feature rather than a style difference.
func TestVersionRequestRecognisesEverySpelling(t *testing.T) {
	for _, argument := range []string{"-v", "--version"} {
		requested, asJSON := versionRequest([]string{argument})
		if !requested {
			t.Fatalf("%q: want a version request, got none", argument)
		}
		if asJSON {
			t.Fatalf("%q: want the human-readable layout, got JSON", argument)
		}
	}
}

// TestVersionRequestSurvivesAPositionalArgument verifies the request is found
// after a positional argument.
//
// Go's flag package stops parsing at the first positional argument, so a
// flag-set-based dispatch would answer a status query for "status -v". The raw
// scan is what makes this work.
func TestVersionRequestSurvivesAPositionalArgument(t *testing.T) {
	cases := [][]string{
		{"status", "-v"},
		{"check", "some/task", "--version"},
		{"launch", "demo/hello", "-v"},
	}
	for _, args := range cases {
		requested, _ := versionRequest(args)
		if !requested {
			t.Fatalf("%q: want a version request, got none", args)
		}
	}
}

// TestVersionRequestIgnoresAnOptionValue verifies a -v used as another option's
// value is not a version request.
//
// "--tasks-root -v" names a folder. Treating it as a request would make a valid
// command line print a version block instead of checking the tree.
func TestVersionRequestIgnoresAnOptionValue(t *testing.T) {
	cases := [][]string{
		{"check", "--tasks-root", "-v"},
		{"run", "--tasks-root", "--version"},
	}
	for _, args := range cases {
		requested, _ := versionRequest(args)
		if requested {
			t.Fatalf("%q: want no version request, got one", args)
		}
	}

	// The same option followed by a real request must still be recognised, so the
	// skip does not swallow the request itself.
	requested, _ := versionRequest([]string{"--tasks-root", "-v", "--version"})
	if !requested {
		t.Fatal("want a version request after an option value, got none")
	}
}

// TestVersionRequestHonoursTheTerminator verifies everything after -- is
// positional.
func TestVersionRequestHonoursTheTerminator(t *testing.T) {
	requested, _ := versionRequest([]string{"check", "--", "-v"})
	if requested {
		t.Fatal("want no version request after --, got one")
	}
}

// TestVersionRequestParsesJSONFromRawArguments verifies --json is read from the
// raw arguments too, including an explicit false.
func TestVersionRequestParsesJSONFromRawArguments(t *testing.T) {
	cases := []struct {
		args   []string
		asJSON bool
	}{
		{[]string{"--version", "--json"}, true},
		{[]string{"--json", "--version"}, true},
		{[]string{"--version", "--json=true"}, true},
		{[]string{"--version", "--json=false"}, false},
		{[]string{"--version"}, false},
	}
	for _, testCase := range cases {
		requested, asJSON := versionRequest(testCase.args)
		if !requested {
			t.Fatalf("%q: want a version request, got none", testCase.args)
		}
		if asJSON != testCase.asJSON {
			t.Fatalf("%q: want asJSON=%v, got %v", testCase.args, testCase.asJSON, asJSON)
		}
	}
}

// TestVersionRequestIgnoresAnUnrelatedCommandLine verifies an ordinary command
// line is not mistaken for a version request.
func TestVersionRequestIgnoresAnUnrelatedCommandLine(t *testing.T) {
	cases := [][]string{
		nil,
		{"status"},
		{"check", "--json"},
		{"launch", "demo/hello", "--wait"},
		{"stop", "demo/hello", "--force"},
	}
	for _, args := range cases {
		requested, _ := versionRequest(args)
		if requested {
			t.Fatalf("%q: want no version request, got one", args)
		}
	}
}

// TestPrintVersionTextLayout verifies the human-readable block.
//
// The first line carries the component and the version because the two most
// common machine uses are head -1 and awk 'NR==1{print $2}'. The platform
// belongs only on the toolchain line, because JSON keeps os and arch separate.
func TestPrintVersionTextLayout(t *testing.T) {
	info := versionInfo{
		Component: "topsailai_scheduler",
		Version:   "0.1.0",
		Commit:    "c8d14e294fc6ebf640338dfc42798c3956fb031b",
		TreeState: "clean",
		BuildDate: "2026-12-11T04:46:00Z",
		Toolchain: "go1.25.14",
		Compiler:  "gc",
		OS:        "linux",
		Arch:      "amd64",
	}

	output := captureStdout(t, func() { printVersionText(info) })
	lines := strings.Split(strings.TrimSuffix(output, "\n"), "\n")
	if len(lines) != 6 {
		t.Fatalf("want 6 lines, got %d: %q", len(lines), output)
	}
	if lines[0] != "topsailai_scheduler 0.1.0" {
		t.Fatalf("want the component and version on line 1, got %q", lines[0])
	}
	// Every value must start in the same column, so the labels are padded.
	for _, line := range lines[1:] {
		if !strings.HasPrefix(line, "  ") {
			t.Fatalf("want an indented detail line, got %q", line)
		}
	}
	if !strings.Contains(lines[4], "go1.25.14 linux/amd64") {
		t.Fatalf("want the platform on the toolchain line, got %q", lines[4])
	}
	if strings.Contains(output, "linux/amd64 linux/amd64") {
		t.Fatalf("want the platform once, got %q", output)
	}
}

// TestPrintVersionJSONShape verifies the JSON answer.
//
// The field order is fixed by the struct, so a consumer can rely on it, and the
// object is one line so grep, cut and jq -r all work.
func TestPrintVersionJSONShape(t *testing.T) {
	info := versionInfo{
		Component: "topsailai_scheduler",
		Version:   "0.1.0",
		Commit:    "c8d14e294fc6ebf640338dfc42798c3956fb031b",
		TreeState: "clean",
		BuildDate: "2026-12-11T04:46:00Z",
		Toolchain: "go1.25.14",
		Compiler:  "gc",
		OS:        "linux",
		Arch:      "amd64",
	}

	output := captureStdout(t, func() { printVersionJSON(info) })
	if strings.Count(output, "\n") != 1 {
		t.Fatalf("want exactly one newline, got %q", output)
	}

	var decoded map[string]any
	if err := json.Unmarshal([]byte(output), &decoded); err != nil {
		t.Fatalf("decode: %v", err)
	}
	for _, key := range []string{
		"component", "version", "commit", "treeState",
		"buildDate", "toolchain", "compiler", "os", "arch",
	} {
		if _, present := decoded[key]; !present {
			t.Fatalf("want key %q, got %v", key, decoded)
		}
	}
	if len(decoded) != 9 {
		t.Fatalf("want 9 keys, got %d: %v", len(decoded), decoded)
	}

	// The toolchain must not repeat the platform in JSON.
	if toolchain, _ := decoded["toolchain"].(string); strings.Contains(toolchain, " ") {
		t.Fatalf("want no platform in the JSON toolchain, got %q", toolchain)
	}
}

// TestNewVersionInfoReadsTheRuntime verifies compiler, os and arch come from the
// runtime rather than from the linker.
//
// They describe the bytes that are running and are always known, so a build that
// injected nothing must still report them.
func TestNewVersionInfoReadsTheRuntime(t *testing.T) {
	info := newVersionInfo()
	if info.Component != componentName {
		t.Fatalf("want component %q, got %q", componentName, info.Component)
	}
	if info.Compiler == "" || info.OS == "" || info.Arch == "" {
		t.Fatalf("want runtime values, got %+v", info)
	}
}

// TestVersionDefaultsAreTheAbsentValues verifies an uninjected build does not
// claim a release.
//
// 0.0.0-unpackaged is not a plausible release number, and unknown is distinct
// from a real hash and from an empty string, so a consumer can tell "not
// injected" from "injected but blank".
func TestVersionDefaultsAreTheAbsentValues(t *testing.T) {
	if version != "0.0.0-unpackaged" {
		t.Fatalf("want the absent version, got %q", version)
	}
	for name, value := range map[string]string{
		"commit":    commit,
		"treeState": treeState,
		"buildDate": buildDate,
		"toolchain": toolchain,
	} {
		if value != "unknown" {
			t.Fatalf("want %s to be unknown, got %q", name, value)
		}
	}
}

// TestRunAnswersVersionBeforeAnythingElse verifies the dispatch order.
//
// A version request must be answered even with no configuration, and it must not
// be turned into a usage error by the empty-command-line branch.
func TestRunAnswersVersionBeforeAnythingElse(t *testing.T) {
	for _, args := range [][]string{{"--version"}, {"-v"}, {"status", "-v"}} {
		output := captureStdout(t, func() {
			if code := run(args); code != exitOK {
				t.Fatalf("%q: want exit %d, got %d", args, exitOK, code)
			}
		})
		if !strings.HasPrefix(output, componentName+" ") {
			t.Fatalf("%q: want a version block, got %q", args, output)
		}
	}
}
