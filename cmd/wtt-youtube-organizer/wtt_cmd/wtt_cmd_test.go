package wtt_cmd

import (
	"bytes"
	"testing"
)

func TestNewCommand_Structure(t *testing.T) {
	cmd := NewCommand()
	if cmd.Use != "wtt" {
		t.Errorf("expected use 'wtt', got %s", cmd.Use)
	}

	subCommands := cmd.Commands()
	expectedSubs := map[string]bool{
		"list-events":     false,
		"list-matches":    false,
		"generate-report": false,
		"audit-all":       false,
	}

	for _, sub := range subCommands {
		if _, ok := expectedSubs[sub.Name()]; ok {
			expectedSubs[sub.Name()] = true
		}
	}

	for name, found := range expectedSubs {
		if !found {
			t.Errorf("missing expected subcommand: %s", name)
		}
	}
}

func TestListMatchesCommand_RequiresEventID(t *testing.T) {
	cmd := newListMatchesCommand()
	cmd.SetArgs([]string{}) // Missing --event-id
	var buf bytes.Buffer
	cmd.SetOut(&buf)
	cmd.SetErr(&buf)

	err := cmd.Execute()
	if err == nil {
		t.Fatalf("expected error when --event-id is omitted, got nil")
	}
}

func TestGenerateReportCommand_RequiresTournamentName(t *testing.T) {
	cmd := newGenerateReportCommand()
	cmd.SetArgs([]string{}) // Missing --tournament-name
	var buf bytes.Buffer
	cmd.SetOut(&buf)
	cmd.SetErr(&buf)

	err := cmd.Execute()
	if err == nil {
		t.Fatalf("expected error when --tournament-name is omitted, got nil")
	}
}

func TestAuditAllCommand_Flags(t *testing.T) {
	cmd := newAuditAllCommand()
	outFlag := cmd.Flag("output")
	if outFlag == nil {
		t.Fatalf("expected --output flag on audit-all")
	}
	threshFlag := cmd.Flag("threshold")
	if threshFlag == nil {
		t.Fatalf("expected --threshold flag on audit-all")
	}
}

func TestGenerateReportCommand_WriteDBFlag(t *testing.T) {
	cmd := newGenerateReportCommand()
	writeFlag := cmd.Flag("write-db")
	if writeFlag == nil {
		t.Fatalf("expected --write-db flag on generate-report command")
	}
	if writeFlag.DefValue != "false" {
		t.Errorf("expected default value 'false', got %s", writeFlag.DefValue)
	}
}

func TestAuditAllCommand_WriteDBFlag(t *testing.T) {
	cmd := newAuditAllCommand()
	writeFlag := cmd.Flag("write-db")
	if writeFlag == nil {
		t.Fatalf("expected --write-db flag on audit-all command")
	}
	if writeFlag.DefValue != "false" {
		t.Errorf("expected default value 'false', got %s", writeFlag.DefValue)
	}
}

func TestAuditAllCommand_DefaultOutputPathIsRelative(t *testing.T) {
	cmd := newAuditAllCommand()
	outFlag := cmd.Flag("output")
	if outFlag == nil {
		t.Fatalf("expected --output flag on audit-all")
	}
	expected := "wtt_full_database_mapping_audit.json"
	if outFlag.DefValue != expected {
		t.Errorf("expected default output path %q, got %q", expected, outFlag.DefValue)
	}
	for i := 0; i+6 <= len(outFlag.DefValue); i++ {
		if outFlag.DefValue[i:i+6] == "/home/" {
			t.Errorf("default output path must not hardcode /home/, got %q", outFlag.DefValue)
		}
	}
}
