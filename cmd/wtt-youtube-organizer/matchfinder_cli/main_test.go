package matchfinder_cli

import (
	"encoding/json"
	"os/exec"
	"fmt"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

func TestDockerRunArgsCookies(t *testing.T) {
	// Set the global dockerDir to mock environment
	dockerDir = "docker/cuda"

	// Test passing no cookies
	argsWithoutCookies := buildDockerRunArgsNoOutput("test-image", []string{"--some-flag"}, "")

	hasCookiesMount := false
	for _, arg := range argsWithoutCookies {
		if strings.Contains(arg, "/tmp/cookies.txt") {
			hasCookiesMount = true
		}
	}

	if hasCookiesMount {
		t.Errorf("Expected no cookie mount when cookieFile is empty, but found: %v", argsWithoutCookies)
	}

	// Test passing a cookies file
	mockCookieFile := "/tmp/mock_yt_cookies.txt"
	argsWithCookies := buildDockerRunArgsNoOutput("test-image", []string{"--some-flag"}, mockCookieFile)

	hasCookiesMount = false
	expectedMount := "-v"
	expectedTarget := "/tmp/mock_yt_cookies.txt:/tmp/cookies.txt"

	for i, arg := range argsWithCookies {
		if arg == expectedMount && i+1 < len(argsWithCookies) && argsWithCookies[i+1] == expectedTarget {
			hasCookiesMount = true
			break
		}
	}

	if !hasCookiesMount {
		t.Errorf("Expected to find '-v /tmp/mock_yt_cookies.txt:/tmp/cookies.txt:ro' in args, but got: %v", argsWithCookies)
	}
}

func TestDockerRunArgsFullCookies(t *testing.T) {
	dockerDir = "docker/cuda"

	// Ensure buildDockerRunArgs (the one with output dir) also sets it
	argsWithCookies := buildDockerRunArgs("test-image", "/out", []string{"--some-flag"}, "/tmp/mock_yt_cookies.txt")

	hasCookiesMount := false
	for i, arg := range argsWithCookies {
		if arg == "-v" && i+1 < len(argsWithCookies) && argsWithCookies[i+1] == "/tmp/mock_yt_cookies.txt:/tmp/cookies.txt:ro" {
			hasCookiesMount = true
			break
		}
	}

	// In full build args, we NO LONGER mount cookies file explicitly. We mount it via the parent /output directory!
	if hasCookiesMount {
		t.Errorf("Expected NO explicit cookie mount in full build args (should use /output), but got: %v", argsWithCookies)
	}
}

func TestGetCookiesPathFailsWhenNotInPath(t *testing.T) {
	// Enable the flag for the test
	getCookies = true
	defer func() { getCookies = false }()

	// Save original PATH
	origPath := os.Getenv("PATH")
	defer os.Setenv("PATH", origPath)

	// Wipe out PATH so exec.LookPath is guaranteed to fail
	os.Setenv("PATH", "/this/path/does/not/exist")

	_, err := getCookiesPath("/tmp")

	if err == nil {
		t.Fatal("Expected an error because ytdlp-rookie is not in PATH, but got nil")
	}

	expectedErrorMsg := "--get_cookies specified but ytdlp-rookie binary not found"
	if !strings.Contains(err.Error(), expectedErrorMsg) {
		t.Errorf("Expected error to contain %q, but got: %v", expectedErrorMsg, err)
	}
}

func TestProcessQueueVideos_PassesVideoTitleToContainerArgs(t *testing.T) {
	tmpDir, err := os.MkdirTemp("", "queue-test-")
	if err != nil {
		t.Fatalf("failed to create temp dir: %v", err)
	}
	defer os.RemoveAll(tmpDir)

	queueFile := filepath.Join(tmpDir, "test_queue.json")
	queueEntries := []QueueEntry{
		{
			VideoID:    "TEST_VIDEO_1",
			VideoTitle: "ITTF World Youth Championships Teams Final",
			UploadDate: "1763900000",
		},
	}
	if err := SaveQueue(queueFile, queueEntries); err != nil {
		t.Fatalf("failed to save queue: %v", err)
	}

	var capturedArgs []string
	deps := queueProcessorDeps{
		runDocker: func(outputFile string, containerArgs []string) error {
			capturedArgs = containerArgs
			_ = os.WriteFile(outputFile, []byte(`{"matches":[]}`), 0644)
			return nil
		},
		importJSON: func(jsonFilePath string) error {
			return nil
		},
	}

	if err := processQueueVideosWithDeps(queueFile, deps, nil, ""); err != nil {
		t.Fatalf("processQueueVideosWithDeps failed: %v", err)
	}

	hasTitleArg := false
	expectedTitle := "--video_title=ITTF World Youth Championships Teams Final"
	for _, arg := range capturedArgs {
		if arg == expectedTitle {
			hasTitleArg = true
			break
		}
	}

	if !hasTitleArg {
		t.Errorf("expected containerArgs to contain %q, but got %v", expectedTitle, capturedArgs)
	}
}

func TestE2E_PythonModelInitFailurePropagatesToGoQueueProcessor(t *testing.T) {
	tmpDir := t.TempDir()
	queuePath := filepath.Join(tmpDir, "e2e_queue.json")

	queueEntries := []QueueEntry{
		{
			VideoID:    "E2E_FAIL_VIDEO",
			VideoTitle: "E2E Failure Video",
			UploadDate: "1796224864",
		},
	}
	if err := SaveQueue(queuePath, queueEntries); err != nil {
		t.Fatalf("failed to save queue: %v", err)
	}

	projectRoot, err := filepath.Abs("../../..")
	if err != nil {
		t.Fatalf("failed to resolve project root: %v", err)
	}
	matchFinderPy := filepath.Join(projectRoot, "ocr_extractor", "match_start_finder.py")
	if _, err := os.Stat(matchFinderPy); err != nil {
		t.Fatalf("match_start_finder.py not found at %s: %v", matchFinderPy, err)
	}

	// Create a dummy video file for testing
	dummyVideo := filepath.Join(tmpDir, "dummy.mp4")
	if err := os.WriteFile(dummyVideo, []byte("fake video content"), 0644); err != nil {
		t.Fatalf("failed to create dummy video: %v", err)
	}

	// Python test harness script that runs match_start_finder with a simulated failing processor
	harnessPy := filepath.Join(tmpDir, "run_harness.py")
	harnessCode := fmt.Sprintf(`
import sys, os
sys.path.insert(0, %q)
import match_start_finder

class FailingProcessor(match_start_finder.TestWttVideoProcessor):
    def __init__(self):
        super().__init__("fake.json")
    def initialize_scoreboard_model(self):
        return False

# Monkeypatch processor creation
orig_finder_init = match_start_finder.MatchStartFinder.__init__
def patched_init(self, *args, **kwargs):
    kwargs['processor'] = FailingProcessor()
    orig_finder_init(self, *args, **kwargs)

match_start_finder.MatchStartFinder.__init__ = patched_init
match_start_finder.main()
`, filepath.Join(projectRoot, "ocr_extractor"))

	if err := os.WriteFile(harnessPy, []byte(harnessCode), 0644); err != nil {
		t.Fatalf("failed to create harness script: %v", err)
	}

	var capturedOutput string
	deps := queueProcessorDeps{
		runDocker: func(outputFile string, containerArgs []string) error {
			capturedOutput = outputFile
			// Execute Python harness
			pyBin := filepath.Join(projectRoot, "qwen_venv", "bin", "python3")
			if _, err := os.Stat(pyBin); err != nil {
				pyBin = "python3"
			}
			cmd := exec.Command(pyBin, harnessPy,
				"--local_video", dummyVideo,
				"--video_id", "E2E_FAIL_VIDEO",
				"--video_title", "E2E Failure Video",
				"--output_json_file", outputFile,
			)
			out, err := cmd.CombinedOutput()
			if err != nil {
				return fmt.Errorf("python execution failed: %w (output: %s)", err, string(out))
			}
			return nil
		},
		importJSON: func(jsonFilePath string) error {
			return nil
		},
	}

	err = processQueueVideosWithDeps(queuePath, deps, nil, "")
	if err != nil {
		t.Fatalf("processQueueVideosWithDeps failed: %v", err)
	}

	// Verify Python created the structured error JSON file
	data, err := os.ReadFile(capturedOutput)
	if err != nil {
		t.Fatalf("failed to read captured output file: %v", err)
	}

	var errReport struct {
		VideoID       string `json:"video_id"`
		Status        string `json:"status"`
		ErrorCode     string `json:"error_code"`
		ErrorCategory string `json:"error_category"`
		Error         string `json:"error"`
	}
	if err := json.Unmarshal(data, &errReport); err != nil {
		t.Fatalf("failed to unmarshal Python structured error JSON: %v (raw: %s)", err, string(data))
	}

	if errReport.Status != "error" {
		t.Errorf("expected status 'error', got %q", errReport.Status)
	}
	if errReport.ErrorCode != "MODEL_INIT_FAILED" {
		t.Errorf("expected error_code 'MODEL_INIT_FAILED', got %q", errReport.ErrorCode)
	}
	if errReport.ErrorCategory != "retryable" {
		t.Errorf("expected error_category 'retryable', got %q", errReport.ErrorCategory)
	}
	if !strings.Contains(errReport.Error, "Failed to initialize score extractor") {
		t.Errorf("expected error message to contain 'Failed to initialize score extractor', got %q", errReport.Error)
	}

	// Verify Go queue processor saw the failure and kept the video in the queue
	remaining, err := LoadQueue(queuePath)
	if err != nil {
		t.Fatalf("LoadQueue failed: %v", err)
	}
	if len(remaining) != 1 {
		t.Fatalf("expected E2E_FAIL_VIDEO to be retained in queue, got %d entries", len(remaining))
	}
	if remaining[0].VideoID != "E2E_FAIL_VIDEO" {
		t.Errorf("expected retained video ID 'E2E_FAIL_VIDEO', got %s", remaining[0].VideoID)
	}
}

func TestBuildDockerRunArgs_NoHardcodedHostCacheMount(t *testing.T) {
	dockerDir = "docker/cuda"
	image := "geonix/wtt-stream-match-finder-cuda:mineru"

	cases := []struct {
		name string
		args []string
	}{
		{
			name: "buildDockerRunArgs",
			args: buildDockerRunArgs(image, "/tmp/out", []string{"--some-flag"}, ""),
		},
		{
			name: "buildDockerRunArgsNoOutput",
			args: buildDockerRunArgsNoOutput(image, []string{"--some-flag"}, ""),
		},
	}

	for _, tc := range cases {
		for _, arg := range tc.args {
			if strings.Contains(arg, "/root/.cache/huggingface") || strings.Contains(arg, "/cache:") {
				t.Errorf("%s unexpectedly contained hardcoded cache mount arg %q in %v", tc.name, arg, tc.args)
			}
		}
	}
}

func TestBuildDockerBuildCommand(t *testing.T) {
	tests := []struct {
		model string
		want  []string
	}{
		{"", []string{"python3", "build.py", "--model", "mineru"}},
		{"  ", []string{"python3", "build.py", "--model", "mineru"}},
		{"MINERU", []string{"python3", "build.py", "--model", "mineru"}},
	}
	for _, tc := range tests {
		got := buildDockerBuildCommand(tc.model)
		if len(got) != len(tc.want) {
			t.Fatalf("buildDockerBuildCommand(%q) = %v, want %v", tc.model, got, tc.want)
		}
		for i := range tc.want {
			if got[i] != tc.want[i] {
				t.Errorf("buildDockerBuildCommand(%q)[%d] = %q, want %q", tc.model, i, got[i], tc.want[i])
			}
		}
	}
}
