package main

import (
	"encoding/json"
	"flag"
	"fmt"
	"os"
	"runtime"
	"strings"
)

// componentName is the name this binary reports as its component.
//
// It is a constant rather than filepath.Base(os.Args[0]) because the answer must
// name the product, not the file the operator happened to invoke. A renamed or
// copied binary would otherwise report a name no other component knows, and a
// test binary would report "main.test".
const componentName = "topsailai_scheduler"

// Build metadata, injected at link time with -ldflags -X.
//
// The defaults are the contract's deliberate absent values, not empty strings: a
// local `go build` must not be mistakable for a shipped release, and a consumer
// must be able to tell "not injected" from "injected but blank".
//
// Only the base product version is injected. The packaging revision
// (0.x.y-<REVISION>) and the development suffix (0.x.y-0.dev<time>.<commit>) are
// deliberately absent: they describe a package, not the product, and a binary
// claiming a version that was never released is worse than one that says it is a
// development build. See docs/Version.md.
var (
	// version is the product version from the repository-root VERSION file.
	version = "0.0.0-unpackaged"
	// commit is the full 40-character hash the binary was built from.
	commit = "unknown"
	// treeState is "clean" or "dirty", never a hash suffix.
	treeState = "unknown"
	// buildDate is the build time in RFC3339 UTC.
	buildDate = "unknown"
	// toolchain is the toolchain's own version string, with no platform.
	toolchain = "unknown"
)

// versionInfo is the JSON shape of a version answer.
//
// The field order is fixed by declaring a struct rather than a map, because the
// JSON layout is the stable contract scripts parse and a map would emit the keys
// in an arbitrary order.
type versionInfo struct {
	Component string `json:"component"`
	Version   string `json:"version"`
	Commit    string `json:"commit"`
	TreeState string `json:"treeState"`
	BuildDate string `json:"buildDate"`
	Toolchain string `json:"toolchain"`
	Compiler  string `json:"compiler"`
	OS        string `json:"os"`
	Arch      string `json:"arch"`
}

// newVersionInfo collects the version answer.
//
// compiler, os and arch are read from the runtime rather than injected, because
// they describe the bytes that are running and are always known. The other
// fields describe the build and can only come from the linker.
func newVersionInfo() versionInfo {
	return versionInfo{
		Component: componentName,
		Version:   version,
		Commit:    commit,
		TreeState: treeState,
		BuildDate: buildDate,
		Toolchain: toolchain,
		Compiler:  runtime.Compiler,
		OS:        runtime.GOOS,
		Arch:      runtime.GOARCH,
	}
}

// printVersion writes the version answer and returns the success exit code.
//
// It writes to stdout only. A version query that writes to stderr has reported a
// failure, which contradicts the answer it just printed, and a caller using
// $(cmd --version) receives an empty string when the output goes to stderr.
func printVersion(asJSON bool) int {
	info := newVersionInfo()
	if asJSON {
		return printVersionJSON(info)
	}
	printVersionText(info)
	return exitOK
}

// printVersionJSON writes the answer as one JSON object on one line.
//
// One line so grep, cut and jq -r all work. json.Marshal is used rather than
// MarshalIndent because the contract requires a single line.
func printVersionJSON(info versionInfo) int {
	encoded, err := json.Marshal(info)
	if err != nil {
		return fail("encode version: %v", err)
	}
	fmt.Fprintf(os.Stdout, "%s\n", encoded)
	return exitOK
}

// printVersionText writes the human-readable block.
//
// The first line carries the component name and the version, because the two
// most common machine uses are `head -1` and `awk 'NR==1{print $2}'`. A layout
// that put the version last would force every caller into `tail -1` or a grep,
// which breaks when the detail lines change.
//
// Labels are padded to the longest one so every value starts in the same column.
// The longest label fixes that column, so adding a longer label later requires
// re-padding every line rather than only the new one.
func printVersionText(info versionInfo) {
	fmt.Fprintf(os.Stdout, "%s %s\n", info.Component, info.Version)
	fmt.Fprintf(os.Stdout, "  %-10s %s\n", "commit:", info.Commit)
	fmt.Fprintf(os.Stdout, "  %-10s %s\n", "treeState:", info.TreeState)
	fmt.Fprintf(os.Stdout, "  %-10s %s\n", "buildDate:", info.BuildDate)
	// The platform belongs only on this line. JSON keeps os and arch as separate
	// keys, so repeating them inside toolchain would give a consumer two sources
	// for one fact.
	fmt.Fprintf(os.Stdout, "  %-10s %s %s/%s\n", "toolchain:", info.Toolchain, info.OS, info.Arch)
	fmt.Fprintf(os.Stdout, "  %-10s %s\n", "compiler:", info.Compiler)
}

// versionRequest reports whether the raw arguments ask for the version, and
// whether the answer must be JSON.
//
// The raw arguments are scanned rather than a parsed flag set, because Go's flag
// package stops parsing at the first positional argument: `status -v` would never
// reach a flag set declared for the version. Scanning here also means the answer
// is produced before configuration is loaded, so a version query can never become
// a configuration error.
//
// An option that takes a separate value consumes the next word, so
// `--tasks-root -v` names a folder rather than asking for a version. The set of
// such options is derived from the same declarations the subcommands use, so a
// new option is covered without a second list.
func versionRequest(args []string) (requested bool, asJSON bool) {
	for index := 0; index < len(args); index++ {
		argument := args[index]
		// Everything after -- is positional, so a --json there is an argument to
		// a subcommand rather than a request for JSON output.
		if argument == "--" {
			break
		}
		switch argument {
		case "-v", "--version":
			requested = true
			continue
		case "--json", "--json=true":
			asJSON = true
			continue
		case "--json=false":
			asJSON = false
			continue
		}
		if strings.HasPrefix(argument, "-") && argument != "-" && consumesValue(argument) {
			index++
		}
	}
	return requested, asJSON
}

// consumesValue reports whether argument is an option whose value is the next
// command-line word, in any subcommand.
//
// The union is used rather than the current subcommand's set because a version
// request may arrive before any subcommand is named, as in
// `--tasks-root -v --version`.
func consumesValue(argument string) bool {
	for _, flags := range allCommandFlags() {
		if takesSeparateValue(flags, argument) {
			return true
		}
	}
	return false
}

// allCommandFlags returns every flag set the binary declares.
//
// It builds them through the same constructors the subcommands use, so the
// value-consuming options are read from the real declarations. A hand-written
// list of option names would drift the first time an option is added.
func allCommandFlags() []*flag.FlagSet {
	runSet, _ := runFlags()
	statusSet, _ := statusFlags()
	checkSet, _, _ := checkFlags()
	launchSet, _, _ := launchFlags()
	stopSet, _, _ := stopFlags()
	return []*flag.FlagSet{runSet, statusSet, checkSet, launchSet, stopSet}
}
