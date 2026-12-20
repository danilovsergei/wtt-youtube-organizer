// Package matchfinder_cli provides a wrapper to run match-finder Docker container
// with automatic GPU group detection for Intel OpenVINO acceleration.
package matchfinder_cli

import (
	"bufio"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"os"
	"os/exec"
	"path/filepath"
	"strconv"
	"strings"
	"sync"
	"time"
	"wtt-youtube-organizer/config"
	"wtt-youtube-organizer/db/importer"
	"context"
	"wtt-youtube-organizer/utils"
	"github.com/jackc/pgx/v5"

	"github.com/spf13/cobra"
	"github.com/spf13/pflag"
)

var (
	alignRecent bool
	imageName = "wtt-stream-match-finder-openvino"
	dockerDir = "docker/openvino"
)

// logWriter is a multi-writer that writes to both console and log file
var logWriter io.Writer
var logFile *os.File

// setupLogging creates a log file and sets up dual logging (console + file)
func setupLogging() error {
	logDir := filepath.Join(config.GetProjectConfigDir(), "log")
	if err := os.MkdirAll(logDir, 0755); err != nil {
		return fmt.Errorf("failed to create log directory: %w", err)
	}

	timestamp := time.Now().Format("20060102-150405")
	logPath := filepath.Join(logDir, fmt.Sprintf("matchfinder-%s.log", timestamp))

	var err error
	logFile, err = os.Create(logPath)
	if err != nil {
		return fmt.Errorf("failed to create log file: %w", err)
	}

	logWriter = io.MultiWriter(os.Stdout, logFile)
	fmt.Fprintf(logWriter, "Log file: %s\n\n", logPath)
	return nil
}

// closeLogging closes the log file
func closeLogging() {
	if logFile != nil {
		logFile.Close()
	}
}

// logPrintf prints to both console and log file
func logPrintf(format string, a ...interface{}) {
	if logWriter != nil {
		fmt.Fprintf(logWriter, format, a...)
	} else {
		fmt.Printf(format, a...)
	}
}

// logPrintln prints to both console and log file
func logPrintln(a ...interface{}) {
	if logWriter != nil {
		fmt.Fprintln(logWriter, a...)
	} else {
		fmt.Println(a...)
	}
}

const example = `
		# Show new streams since latest upload date (dry run)
		{cmd} matchfinder --show_new_streams

		# Show new streams and save to file
		{cmd} matchfinder --show_new_streams --output_json /path/to/results.json

		# Process all new streams (uses database)
		{cmd} matchfinder --process_new_streams

		# Process all streams after a specific video ID
		{cmd} matchfinder --process_new_streams VIDEO_ID

		# Custom output location
		{cmd} matchfinder --output_json /path/to/results.json -- --youtube_video "https://youtube.com/watch?v=xyz123"

		# Pass additional flags to container after --
		{cmd} matchfinder --output_json /path/to/results.json -- --youtube_video "https://..." --only_extract_video_metadata
`

var (
	outputJSON       string
	addNewStreams    bool
	processQueueName string
	showNewStreams   bool
	excludeProcessed bool
	cudaDeviceID     int
	getCookies       bool
	modelName          string
	concurrencyWorkers  int = 2
	processLiveStreams  bool
	liveVideoID         string
	liveIntervalMinutes int
)

func getCudaDevices() []string {
	cmd := exec.Command("nvidia-smi", "--query-gpu=index,name", "--format=csv,noheader")
	out, err := cmd.Output()
	if err != nil {
		return nil
	}

	lines := strings.Split(strings.TrimSpace(string(out)), "\n")
	var devices []string
	for _, line := range lines {
		if strings.TrimSpace(line) != "" {
			devices = append(devices, strings.TrimSpace(line))
		}
	}
	return devices
}

func getCudaDeviceName(id int) string {
	devices := getCudaDevices()
	prefix := fmt.Sprintf("%d,", id)
	for _, dev := range devices {
		if strings.HasPrefix(strings.TrimSpace(dev), prefix) {
			// Extract just the name
			parts := strings.SplitN(dev, ",", 2)
			if len(parts) == 2 {
				return strings.TrimSpace(parts[1])
			}
		}
	}
	return ""
}

func hasCUDA() bool {
	if os.Getenv("FORCE_OPENVINO") == "1" {
		return false
	}
	err := exec.Command("nvidia-smi").Run()
	return err == nil
}

func hasNvidiaDocker() bool {
	// check if docker actually can mount gpus
	cmd := exec.Command("docker", "run", "--rm", "--gpus", "all", "ubuntu", "nvidia-smi")
	err := cmd.Run()
	if err == nil {
		return true
	}

	// If standard fails, check if privileged works
	cmdPriv := exec.Command("docker", "run", "--rm", "--privileged", "--gpus", "all", "ubuntu", "nvidia-smi")
	errPriv := cmdPriv.Run()
	if errPriv == nil {
		return true
	}

	return false
}

func getCookiesPath(outputDir string) (string, error) {
	if outputDir == "" {
		outputDir = os.TempDir()
	}
	cookieFile := filepath.Join(outputDir, "yt_cookies.txt")

	// 1. Automatically run ytdlp-rookie if available to extract fresh, up-to-date cookies from browser
	var cmdPath string
	if p, err := exec.LookPath("ytdlp-rookie"); err == nil {
		cmdPath = p
	} else if exePath, err := os.Executable(); err == nil {
		sibling := filepath.Join(filepath.Dir(exePath), "ytdlp-rookie")
		if _, err := os.Stat(sibling); err == nil {
			cmdPath = sibling
		}
	}
	if cmdPath == "" {
		if _, err := os.Stat("bin/ytdlp-rookie"); err == nil {
			cmdPath = "bin/ytdlp-rookie"
		}
	}

	if cmdPath != "" {
		cmd := exec.Command(cmdPath)
		output, err := cmd.CombinedOutput()
		if err == nil && len(output) > 0 && strings.Contains(string(output), "Netscape") {
			cfgCookie := filepath.Join(config.GetProjectConfigDir(), "youtube_cookies.txt")
			_ = os.WriteFile(cfgCookie, output, 0644)
			if err := os.WriteFile(cookieFile, output, 0666); err == nil {
				os.Chmod(cookieFile, 0777)
				logPrintf("Extracted fresh YouTube cookies using %s\n", cmdPath)
				return cookieFile, nil
			}
		} else if getCookies && err != nil {
			return "", fmt.Errorf("failed to run ytdlp-rookie: %v\nOutput: %s", err, string(output))
		}
	} else if getCookies {
		return "", fmt.Errorf("--get_cookies specified but ytdlp-rookie binary not found in PATH or bin/ytdlp-rookie")
	}

	// 2. Fallback: Check if user has an existing cookies file in config directory
	cfgCookie := filepath.Join(config.GetProjectConfigDir(), "youtube_cookies.txt")
	if info, err := os.Stat(cfgCookie); err == nil && info.Size() > 0 {
		data, err := os.ReadFile(cfgCookie)
		if err == nil {
			if err := os.WriteFile(cookieFile, data, 0666); err == nil {
				os.Chmod(cookieFile, 0777)
				logPrintf("Using existing YouTube cookies from %s\n", cfgCookie)
				return cookieFile, nil
			}
		}
	}

	return "", nil
}

func initDockerVars(extraArgs []string) {
	if hasCUDA() {
		if !hasNvidiaDocker() {
			fmt.Println("\nERROR: NVIDIA GPU detected, but Docker is missing the NVIDIA Container Toolkit.")
			fmt.Println("To enable GPU acceleration in Docker, please run:")
			fmt.Println("  sudo apt-get install -y nvidia-container-toolkit")
			fmt.Println("  sudo nvidia-ctk runtime configure --runtime=docker")
			fmt.Println("  sudo systemctl restart docker")
			os.Exit(1)
		}

		// Check for multiple GPUs and require explicit selection
		devices := getCudaDevices()
		if len(devices) > 1 {
			// Check if the cobra flag was set, or if it was passed manually in extraArgs
			hasDeviceFlag := cudaDeviceID >= 0
			for _, arg := range extraArgs {
				if strings.Contains(arg, "--cuda_device_id") {
					hasDeviceFlag = true
					break
				}
			}
			if !hasDeviceFlag {
				fmt.Println("\nERROR: Multiple NVIDIA GPUs detected. You must explicitly specify which one to use.")
				fmt.Println("Available devices:")
				for _, dev := range devices {
					fmt.Printf("  %s\n", dev)
				}
				fmt.Println("\nPlease run the command again and append: --cuda_device_id <number>")
				os.Exit(1)
			}
		}

		switch strings.ToLower(modelName) {
		case "qwen":
			imageName = "geonix/wtt-stream-match-finder-cuda:qwen"
		case "mineru":
			imageName = "geonix/wtt-stream-match-finder-cuda:mineru"
		default:
			if strings.TrimSpace(modelName) != "" {
				imageName = fmt.Sprintf("geonix/wtt-stream-match-finder-cuda:%s", modelName)
			} else {
				imageName = "geonix/wtt-stream-match-finder-cuda:mineru"
			}
		}
		dockerDir = "docker/cuda"
	}
}

func NewCommand() *cobra.Command {
	cmd := &cobra.Command{
		Use:   "matchfinder",
		Short: "Run match-finder in Docker container with GPU acceleration",
		Long: `Wrapper to run match-finder Docker container with automatic GPU group detection 
for Intel OpenVINO acceleration.

When --show_new_streams is provided:
  - Queries database for video ID from day before latest upload date
  - Runs Docker with --only_extract_video_metadata to show new streams
  - Shows list of new streams (dry run unless you process them)

When --process_new_streams is provided:
  - Uses VIDEO_ID arg if provided, otherwise queries database for latest upload date
  - Generates temp output file automatically
  - Runs Docker container to find matches
  - Imports results to database automatically

For custom usage, use --output_json with -- separator for container flags.`,
		Example:      utils.FormatExample.Replace(example),
		SilenceUsage: true,
		RunE: func(cmd *cobra.Command, args []string) error {
			return runMatchFinder(args)
		},
	}
	initCmd(cmd.Flags())
	return cmd
}

func initCmd(flags *pflag.FlagSet) {
	flags.StringVar(&outputJSON, "output_json", "", "Output JSON file path (optional with --show_new_streams)")
	flags.BoolVar(&addNewStreams, "add_new_streams", false, "Fetch new streams and add to processing queue (optionally specify VIDEO_ID as arg)")
	flags.StringVar(&processQueueName, "process", "", "Process videos from the specified queue file (e.g., latest_streams)")
	flags.BoolVar(&showNewStreams, "show_new_streams", false, "Show new streams since day before latest upload date in database")
	flags.BoolVar(&excludeProcessed, "exclude_processed", false, "When used with --show_new_streams, only show videos not yet processed")
	flags.IntVar(&cudaDeviceID, "cuda_device_id", -1, "The ID of the CUDA device to use for PyTorch (if multiple are available)")
	flags.BoolVar(&getCookies, "get_cookies", false, "Run ytdlp-rookie to extract browser cookies and pass them to yt-dlp")
	flags.StringVar(&modelName, "model", "mineru", "The model to use for extraction (e.g. mineru, qwen)")
	flags.IntVarP(&concurrencyWorkers, "concurrency", "j", 2, "Number of concurrent video extraction workers (default: 2)")
	flags.BoolVar(&alignRecent, "align_recent", false, "Run periodic alignment check on tournaments with Round Match entries from the last 2 days")
	flags.BoolVar(&processLiveStreams, "process_live_streams", false, "Discover and incrementally scan currently active YouTube live streams")
	flags.StringVar(&liveVideoID, "live_video_id", "", "Scan a specific live YouTube video ID incrementally (used with --process_live_streams)")
	flags.IntVar(&liveIntervalMinutes, "live_interval_minutes", 0, "Skip live stream if checked within this many minutes (0 = always scan)")
}

// buildContainerArgs constructs the additional arguments to be passed to the Docker container
// based on CLI flags, without mutating the original positional arguments.
func buildContainerArgs(deviceID int) []string {
	var containerArgs []string
	if deviceID >= 0 {
		containerArgs = append(containerArgs, "--cuda_device_id", strconv.Itoa(deviceID))
		if devName := getCudaDeviceName(deviceID); devName != "" {
			containerArgs = append(containerArgs, "--cuda_device_name", devName)
		}
	}
	return containerArgs
}

func getProvidedVideoID(extraArgs []string) string {
	if len(extraArgs) > 0 {
		return extraArgs[0]
	}
	return ""
}

func runMatchFinder(extraArgs []string) error {
	// Keep the original extraArgs intact for positional argument parsing (like Video ID for add_new_streams)
	// We will build a specific containerArgs slice when we actually execute the docker container.
	var containerArgs []string
	if cudaDeviceID >= 0 {
		containerArgs = append(containerArgs, "--cuda_device_id", strconv.Itoa(cudaDeviceID))
		if devName := getCudaDeviceName(cudaDeviceID); devName != "" {
			containerArgs = append(containerArgs, "--cuda_device_name", devName)
		}
	}

	// Temporarily inject into extraArgs strictly for initDockerVars to check --backend openvino
	tempInitArgs := append(extraArgs, containerArgs...)
	initDockerVars(tempInitArgs)
	// Setup dual logging (console + file)
	if err := setupLogging(); err != nil {
		fmt.Printf("Warning: could not setup logging: %v\n", err)
	}
	defer closeLogging()

	var absOutputJSON string

	// Handle --show_new_streams mode
	if showNewStreams {
		// Get video ID from args or database
		var lastVideoID string
		if len(extraArgs) > 0 {
			lastVideoID = extraArgs[0]
			logPrintf("Using provided video ID: %s\n", lastVideoID)
		} else {
			var err error
			lastVideoID, err = importer.GetLatestUploadDateVideoID()
			if err != nil {
				return fmt.Errorf("failed to get video ID from database: %w", err)
			}
			logPrintf("Using latest video ID from database: %s\n", lastVideoID)
		}

		// Always use a temp output file to capture metadata JSON
		tmpDir, err := os.MkdirTemp("", "matchfinder-")
		if err != nil {
			return fmt.Errorf("failed to create temp directory: %w", err)
		}
		if err := os.Chmod(tmpDir, 0777); err != nil {
			return fmt.Errorf("failed to set temp directory permissions: %w", err)
		}
		timestamp := time.Now().Format("20060102-150405")
		metadataJSON := filepath.Join(tmpDir, fmt.Sprintf("metadata-%s.json", timestamp))

		// Build container args for metadata-only extraction
		containerArgs := []string{
			"--only_extract_video_metadata",
			"--process_all_matches_after", lastVideoID,
		}
		containerArgs = append(containerArgs, extraArgs...)

		// Run docker to get metadata JSON
		if err := runDockerContainer(metadataJSON, containerArgs); err != nil {
			return err
		}

		// Also save to user-specified path if provided
		if outputJSON != "" {
			absOut, err := filepath.Abs(outputJSON)
			if err == nil {
				data, readErr := os.ReadFile(metadataJSON)
				if readErr == nil {
					os.WriteFile(absOut, data, 0644)
				}
			}
		}

		// Parse the metadata JSON
		videos, err := importer.ParseVideoMetadataJSON(metadataJSON)
		if err != nil {
			logPrintf("Warning: could not parse metadata: %v\n", err)
			return nil
		}

		if len(videos) == 0 {
			logPrintln("No new streams found.")
			return nil
		}

		// Collect video IDs and check database
		youtubeIDs := make([]string, len(videos))
		for i, v := range videos {
			youtubeIDs[i] = v.VideoID
		}

		processedMap, err := importer.GetProcessedVideoIDs(youtubeIDs)
		if err != nil {
			logPrintf("Warning: could not check database: %v\n", err)
			processedMap = map[string]bool{}
		}

		// Print formatted table with PROCESSED column
		logPrintf("\nFound %d video(s) after %s:\n\n", len(videos), lastVideoID)
		logPrintf("%-12s %-16s %-10s %s\n", "UPLOAD_DATE", "VIDEO_ID", "PROCESSED", "TITLE")
		logPrintln(strings.Repeat("-", 120))

		processedCount := 0
		displayedCount := 0
		for _, v := range videos {
			isProcessed := processedMap[v.VideoID]
			if isProcessed {
				processedCount++
			}
			// Skip processed videos if --exclude_processed is set
			if excludeProcessed && isProcessed {
				continue
			}
			uploadDate := v.UploadDate
			if ts, err := strconv.ParseInt(uploadDate, 10, 64); err == nil {
				uploadDate = time.Unix(ts, 0).UTC().Format("2006-01-02")
			}
			processed := "no"
			if isProcessed {
				processed = "yes"
			}
			logPrintf("%-12s %-16s %-10s %s\n", uploadDate, v.VideoID, processed, v.VideoTitle)
			displayedCount++
		}

		logPrintf("\nTotal: %d videos (%d processed, %d new)\n",
			len(videos), processedCount, len(videos)-processedCount)
		if excludeProcessed {
			logPrintf("Showing: %d unprocessed videos (--exclude_processed)\n", displayedCount)
		}

		return nil
	}

	if alignRecent {
		return runPeriodicRecentAlignment()
	}

	if processLiveStreams {
		return runProcessLiveStreams(containerArgs)
	}

	// Handle --add_new_streams mode
	if addNewStreams {
		// Determine video_id and queue name
		var providedVideoID string
		if len(extraArgs) > 0 {
			providedVideoID = extraArgs[0]
			logPrintf("Fetching streams after video ID: %s\n", providedVideoID)
		}

		// Queue name depends on whether video_id was provided
		queueName := QueueFileName(providedVideoID)
		queuePath := QueueFilePath(queueName)

		// Check if queue already exists
		existingQueue, err := LoadQueue(queuePath)
		if err != nil {
			return fmt.Errorf("failed to load queue: %w", err)
		}

		var candidateVideoIDs []string
		if len(existingQueue) > 0 {
			// Queue exists: use all entries from newest to oldest as candidates
			for _, e := range existingQueue {
				candidateVideoIDs = append(candidateVideoIDs, e.VideoID)
			}
			logPrintf("Queue exists with %d entries. Using top video ID: %s\n",
				len(existingQueue), candidateVideoIDs[0])
			// Also append recent database video IDs as fallbacks
			if providedVideoID == "" {
				if dbIDs, dbErr := importer.GetRecentUploadDateVideoIDs(10); dbErr == nil {
					candidateVideoIDs = append(candidateVideoIDs, dbIDs...)
				}
			}
		} else if providedVideoID != "" {
			// New queue with provided video_id
			candidateVideoIDs = []string{providedVideoID}
		} else {
			// New queue without video_id: use latest videos from database
			candidateVideoIDs, err = importer.GetRecentUploadDateVideoIDs(10)
			if err != nil {
				return fmt.Errorf("failed to get recent video IDs from database: %w", err)
			}
		}

		// Create docker-based stream fetcher
		fetcher := &dockerStreamFetcher{extraArgs: containerArgs}

		// Load settings for filter
		settings, _ := config.LoadSettings()
		filterTitle := ""
		if settings != nil {
			filterTitle = settings.AddNewStreamsFilter
		}

		// Always filter out already-processed videos
		// (docker may return duplicates from the latest upload_date that are already in DB)
		checker := &dbProcessedChecker{}
		var count int
		count, err = AddNewStreamsWithFallback(queuePath, candidateVideoIDs, fetcher, filterTitle, checker)
		if err != nil {
			return err
		}

		logPrintf("\n=== Queue Update ===\n")
		logPrintf("Queue file: %s\n", queuePath)
		logPrintf("New videos added: %d\n", count)

		// Reload to show current size
		updatedQueue, _ := LoadQueue(queuePath)
		logPrintf("Current queue size: %d\n", len(updatedQueue))

		return nil
	}

	// Handle --process mode
	if processQueueName != "" {
		// Add .json extension if not provided
		queueName := processQueueName
		if !strings.HasSuffix(queueName, ".json") {
			queueName = queueName + ".json"
		}
		queuePath := QueueFilePath(queueName)

		logPrintf("Processing queue: %s\n", queuePath)
		return processQueueVideos(queuePath, containerArgs)
	}

	// Standard mode - require --output_json and pass extra args to container
	if outputJSON == "" {
		return fmt.Errorf("--output_json is required (or use --add_new_streams)")
	}

	if len(extraArgs) == 0 {
		return fmt.Errorf("container arguments required after -- (e.g., --youtube_video URL)")
	}

	var err error
	absOutputJSON, err = filepath.Abs(outputJSON)
	if err != nil {
		return fmt.Errorf("invalid output path: %w", err)
	}

	return runDockerContainer(absOutputJSON, append(extraArgs, containerArgs...))
}

// dbProcessedChecker implements ProcessedChecker using the real database.
type dbProcessedChecker struct{}

func (d *dbProcessedChecker) GetProcessedVideoIDs(youtubeIDs []string) (map[string]bool, error) {
	return importer.GetProcessedVideoIDs(youtubeIDs)
}

// dockerStreamFetcher implements StreamFetcher using the Docker container.
type dockerStreamFetcher struct {
	extraArgs []string
	runDocker func(outputFile string, containerArgs []string) error
}

func (d *dockerStreamFetcher) FetchStreamsAfter(afterVideoID string) ([]QueueEntry, error) {
	initDockerVars(d.extraArgs)
	// Create temp directory for metadata output
	tmpDir, err := os.MkdirTemp("", "matchfinder-")
	if err != nil {
		return nil, fmt.Errorf("failed to create temp directory: %w", err)
	}
	if err := os.Chmod(tmpDir, 0777); err != nil {
		return nil, fmt.Errorf("failed to set temp directory permissions: %w", err)
	}
	ts := time.Now().Format("20060102-150405")
	metadataJSON := filepath.Join(tmpDir, fmt.Sprintf("metadata-%s.json", ts))

	containerArgs := []string{
		"--only_extract_video_metadata",
		// Use = syntax so Python's argparse doesn't confuse video IDs starting with hyphens (e.g. -8NJu5XO23U) as flags
		"--process_all_matches_after=" + afterVideoID,
	}
	containerArgs = append(containerArgs, d.extraArgs...)

	runner := d.runDocker
	if runner == nil {
		runner = runDockerContainer
	}

	if err := runner(metadataJSON, containerArgs); err != nil {
		return nil, fmt.Errorf("docker container failed: %w", err)
	}

	// If the metadata JSON doesn't exist, Docker exited successfully but
	// found no new videos (e.g., all streams are older than afterVideoID).
	if _, err := os.Stat(metadataJSON); os.IsNotExist(err) {
		logPrintln("No new streams found (metadata file not created).")
		return []QueueEntry{}, nil
	}

	videos, err := importer.ParseVideoMetadataJSON(metadataJSON)
	if err != nil {
		return nil, fmt.Errorf("failed to parse metadata: %w", err)
	}

	return VideosToQueueEntries(videos), nil
}

// queueProcessorDeps holds injectable dependencies for processQueueVideos.
type queueProcessorDeps struct {
	// runDocker runs the Docker container and writes output JSON.
	runDocker func(outputFile string, containerArgs []string) error
	// importJSON imports matches from a JSON file to the database.
	importJSON func(jsonFilePath string) error
}

// defaultQueueDeps returns real production dependencies.
func defaultQueueDeps() queueProcessorDeps {
	return queueProcessorDeps{
		runDocker:  runDockerContainer,
		importJSON: importer.ImportMatchesFromJSON,
	}
}

// processQueueVideos processes videos from the queue one by one (oldest first).
// After each video is successfully processed and imported, it's removed from the queue.
func processQueueVideos(queuePath string, containerArgs []string) error {
	settings, _ := config.LoadSettings()
	processFilter := ""
	if settings != nil {
		processFilter = settings.ProcessFilter
	}
	return processQueueVideosWithDeps(queuePath, defaultQueueDeps(), containerArgs, processFilter, concurrencyWorkers)
}

// processQueueVideosWithDeps is the testable implementation of processQueueVideos.
// Processes videos oldest-first: successful videos are removed from queue,
// failed videos (docker error) are kept in queue for retry and processing continues.
func processQueueVideosWithDeps(queuePath string, deps queueProcessorDeps, extraArgs []string, processFilter string, concurrency ...int) error {
	// Clean up any stale containers from previous runs once before launching workers
	killStaleMatchFinderContainers()

	queue, err := LoadQueue(queuePath)
	if err != nil {
		return fmt.Errorf("failed to load queue: %w", err)
	}

	if len(queue) == 0 {
		logPrintln("\n=== Queue is empty. All videos processed! ===")
		return nil
	}

	// 1. Initial cleanup of PARA and Spanish commentary videos in queue
	var initialCleaned []QueueEntry
	unwantedRemoved := 0
	for _, entry := range queue {
		lowerTitle := strings.ToLower(entry.VideoTitle)
		if paraWordRegex.MatchString(entry.VideoTitle) {
			logPrintf("Skipping and removing video %s (%s) - Title contains 'PARA'\n", entry.VideoTitle, entry.VideoID)
			unwantedRemoved++
			continue
		}
		if strings.Contains(lowerTitle, "spanish") || strings.Contains(lowerTitle, "esp comms") {
			logPrintf("Skipping and removing video %s (%s) - Title contains 'spanish'\n", entry.VideoTitle, entry.VideoID)
			unwantedRemoved++
			continue
		}
		initialCleaned = append(initialCleaned, entry)
	}
	if unwantedRemoved > 0 {
		queue = initialCleaned
		_ = SaveQueue(queuePath, queue)
	}

	// 2. Identify candidate videos to process in oldest-first order (queue is stored newest-first)
	var candidateVideos []QueueEntry
	seenCandidateIDs := make(map[string]bool)
	for i := len(queue) - 1; i >= 0; i-- {
		entry := queue[i]
		if seenCandidateIDs[entry.VideoID] {
			continue
		}
		if processFilter != "" && !strings.Contains(entry.VideoTitle, processFilter) {
			logPrintf("\n=== Skipping queue [%d remaining] ===\n", len(queue))
			logPrintf("Skipping video %s (%s) - Title does not contain process_filter: '%s'\n", entry.VideoTitle, entry.VideoID, processFilter)
			continue
		}
		seenCandidateIDs[entry.VideoID] = true
		candidateVideos = append(candidateVideos, entry)
	}

	if len(candidateVideos) == 0 {
		if len(queue) > 0 {
			logPrintf("\n=== %d video(s) remain in queue (skipped by filter) ===\n", len(queue))
		} else {
			logPrintln("\n=== Queue is empty. All videos processed! ===")
		}
		return nil
	}

	// 3. Concurrency worker configuration
	numWorkers := 1
	if len(concurrency) > 0 && concurrency[0] > 1 {
		numWorkers = concurrency[0]
	}
	if numWorkers > len(candidateVideos) {
		numWorkers = len(candidateVideos)
	}

	logPrintf("Starting queue processing with %d worker(s) across %d candidate video(s)...\n", numWorkers, len(candidateVideos))

	jobs := make(chan QueueEntry, len(candidateVideos))
	for _, entry := range candidateVideos {
		jobs <- entry
	}
	close(jobs)

	var (
		queueMu       sync.Mutex
		failedCount   int
		firstFatalErr error
		fatalOnce     sync.Once
		wg            sync.WaitGroup
	)

	removeVideoFromQueue := func(videoID string) error {
		var updated []QueueEntry
		for _, qe := range queue {
			if qe.VideoID != videoID {
				updated = append(updated, qe)
			}
		}
		queue = updated
		return SaveQueue(queuePath, queue)
	}

	for w := 0; w < numWorkers; w++ {
		wg.Add(1)
		go func(workerID int) {
			defer wg.Done()
			for entry := range jobs {
				queueMu.Lock()
				if firstFatalErr != nil {
					queueMu.Unlock()
					return
				}
				logPrintf("\n=== [Worker %d] Processing queue [%d remaining] ===\n", workerID, len(queue))
				logPrintf("[Worker %d] Video: %s (%s)\n", workerID, entry.VideoTitle, entry.VideoID)
				queueMu.Unlock()

				tmpDir, err := os.MkdirTemp("", "matchfinder-")
				if err != nil {
					fatalOnce.Do(func() { firstFatalErr = fmt.Errorf("failed to create temp directory: %w", err) })
					return
				}
				_ = os.Chmod(tmpDir, 0777)
				ts := time.Now().Format("20060102-150405")
				outputFile := filepath.Join(tmpDir, fmt.Sprintf("matches-%s-%s.json", entry.VideoID, ts))

				youtubeURL := fmt.Sprintf("https://www.youtube.com/watch?v=%s", entry.VideoID)
				containerArgs := []string{
					"--youtube_video=" + youtubeURL,
				}
				if entry.VideoTitle != "" {
					containerArgs = append(containerArgs, "--video_title="+entry.VideoTitle)
				}
				if cudaDeviceID >= 0 && !strings.Contains(strings.Join(containerArgs, " "), "--cuda_device_id") {
					containerArgs = append(containerArgs, "--cuda_device_id", strconv.Itoa(cudaDeviceID))
					if devName := getCudaDeviceName(cudaDeviceID); devName != "" {
						containerArgs = append(containerArgs, "--cuda_device_name", devName)
					}
				}
				containerArgs = append(containerArgs, extraArgs...)

				// Run Docker extraction concurrently (NO lock held)
				dockerErr := deps.runDocker(outputFile, containerArgs)

				// Results inspection and database import under mutex lock
				queueMu.Lock()
				if dockerErr != nil {
					var errRes struct {
						Status        string `json:"status"`
						ErrorCode     string `json:"error_code"`
						ErrorCategory string `json:"error_category"`
						Error         string `json:"error"`
						IsBotBlocked  bool   `json:"is_bot_blocked"`
					}
					hasJSON := false
					if data, readErr := os.ReadFile(outputFile); readErr == nil {
						if json.Unmarshal(data, &errRes) == nil {
							hasJSON = true
						}
					}

					isPermanent := false
					isBotBlocked := false
					errorCode := errRes.ErrorCode
					if errorCode == "" {
						errorCode = "UNKNOWN"
					}

					if hasJSON && errRes.ErrorCategory != "" {
						switch errRes.ErrorCategory {
						case "permanent":
							isPermanent = true
						case "bot_blocked":
							isBotBlocked = true
						case "retryable":
							// explicitly retryable
						}
					} else {
						errLower := strings.ToLower(errRes.Error + " " + dockerErr.Error())
						if errRes.IsBotBlocked ||
							strings.Contains(errLower, "sign in to confirm") ||
							strings.Contains(errLower, "not a bot") ||
							strings.Contains(errLower, "bot challenge") ||
							strings.Contains(errLower, "captcha") {
							isBotBlocked = true
						} else {
							var exitErr *exec.ExitError
							if errors.As(dockerErr, &exitErr) {
								if exitErr.ExitCode() == 3 {
									isBotBlocked = true
								} else if exitErr.ExitCode() == 2 {
									isPermanent = true
								}
							} else if strings.Contains(errLower, "unavailable") ||
								strings.Contains(errLower, "deleted") ||
								strings.Contains(errLower, "private") {
								isPermanent = true
							}
						}
					}

					if isPermanent && !isBotBlocked {
						logPrintf("[Worker %d] Video %s is permanently unavailable (%s). Removing from queue...\n", workerID, entry.VideoID, errorCode)
						if err := removeVideoFromQueue(entry.VideoID); err != nil {
							fatalOnce.Do(func() { firstFatalErr = fmt.Errorf("failed to update queue: %w", err) })
							queueMu.Unlock()
							return
						}
						queueMu.Unlock()
						continue
					}

					if isBotBlocked {
						logPrintf("[Worker %d] WARNING: yt-dlp requested sign-in / bot confirmation for video %s.\n", workerID, entry.VideoID)
						logPrintf("[Worker %d] Video %s is NOT deleted. Retaining in queue for retry.\n", workerID, entry.VideoID)
					} else {
						logPrintf("[Worker %d] INFO: Video %s encountered temporary error (%s). Retaining in queue for retry: %v\n", workerID, entry.VideoID, errorCode, dockerErr)
					}
					failedCount++
					queueMu.Unlock()
					continue
				}

				// Import results to database
				logPrintf("\n=== [Worker %d] Importing results to database for %s ===\n", workerID, entry.VideoID)
				if importErr := deps.importJSON(outputFile); importErr != nil {
					logPrintf("ERROR importing video %s: %v\n", entry.VideoID, importErr)
					logPrintf("JSON file: %s\n", outputFile)
					fatalOnce.Do(func() { firstFatalErr = fmt.Errorf("failed to import video %s: %w", entry.VideoID, importErr) })
					queueMu.Unlock()
					return
				}

				if err := removeVideoFromQueue(entry.VideoID); err != nil {
					fatalOnce.Do(func() { firstFatalErr = fmt.Errorf("failed to update queue: %w", err) })
					queueMu.Unlock()
					return
				}

				logPrintf("[Worker %d] Successfully processed and removed from queue: %s\n", workerID, entry.VideoID)
				logPrintf("[Worker %d] Remaining in queue: %d\n", workerID, len(queue))
				queueMu.Unlock()
			}
		}(w + 1)
	}

	wg.Wait()

	if firstFatalErr != nil {
		return firstFatalErr
	}

	if len(queue) > 0 {
		if failedCount > 0 {
			logPrintf("\n=== %d video(s) failed and remain in queue for retry ===\n", failedCount)
		} else {
			logPrintf("\n=== %d video(s) remain in queue (skipped by filter) ===\n", len(queue))
		}
	} else {
		logPrintln("\n=== Queue is empty. All videos processed! ===")
	}

	// Automated periodic alignment check for recent "Round Match" entries (last 2 days)
	if alignErr := runPeriodicRecentAlignment(); alignErr != nil {
		logPrintf("[PERIODIC-ALIGN] Notice: %v\n", alignErr)
	}

	return nil
}
// killStaleMatchFinderContainers finds and kills any running Docker containers
// using the match-finder image. This prevents stale containers from accumulating
// when previous runs didn't clean up properly.
func killStaleMatchFinderContainers() {
	// Find running containers using our image
	cmd := exec.Command("docker", "ps", "-q", "--filter", fmt.Sprintf("ancestor=%s", imageName))
	output, err := cmd.Output()
	if err != nil {
		return // silently ignore errors (docker might not be available)
	}

	containerIDs := strings.TrimSpace(string(output))
	if containerIDs == "" {
		return // no running containers
	}

	// Split by newline in case there are multiple containers
	ids := strings.Fields(containerIDs)
	logPrintf("Killing %d stale match-finder container(s)...\n", len(ids))

	for _, id := range ids {
		killCmd := exec.Command("docker", "kill", id)
		if err := killCmd.Run(); err != nil {
			logPrintf("Warning: failed to kill container %s: %v\n", id, err)
		} else {
			logPrintf("Killed stale container: %s\n", id)
		}
	}
}

// getLogWriter returns logWriter if available, otherwise os.Stdout
func getLogWriter() io.Writer {
	if logWriter != nil {
		return logWriter
	}
	return os.Stdout
}

// runDockerContainerNoOutput runs the container without any output file (stdout only)
func runDockerContainerNoOutput(containerArgs []string) error {
	cookieFile, err := getCookiesPath("")
	if err != nil {
		return err
	}
	if cookieFile != "" {
		containerArgs = append(containerArgs, "--cookies_file", "/tmp/cookies.txt")
		// chmod the temp file explicitly just in case
		os.Chmod(cookieFile, 0666)
	}
	killStaleMatchFinderContainers()

	scriptDir := filepath.Join(getProjectRoot(), "florence_extractor", dockerDir)

	if !dockerImageExists(imageName) {
		logPrintf("Image '%s' not found. Building...\n", imageName)
		if err := dockerComposeBuild(scriptDir); err != nil {
			return fmt.Errorf("failed to build image: %w", err)
		}
		logPrintln()
	}

	videoGID := getGroupID("video", 44)
	renderGID := getGroupID("render", 0)

	logPrintln("Detected GPU groups:")
	logPrintf("  video GID: %d\n", videoGID)
	if renderGID > 0 {
		logPrintf("  render GID: %d\n", renderGID)
	} else {
		logPrintln("  render GID: not found")
	}

	if dockerDir == "docker/cuda" {
		logPrintln("NVIDIA GPU: Using CUDA and --gpus all")
	} else {
		logPrintln("Intel GPU: Using container's built-in drivers")
	}
	logPrintln()

	args := buildDockerRunArgsNoOutput(imageName, videoGID, renderGID, containerArgs, cookieFile)

	cmd := exec.Command("docker", args...)
	cmd.Stdout = getLogWriter()
	cmd.Stderr = getLogWriter()
	cmd.Stdin = os.Stdin

	if err := cmd.Run(); err != nil {
		return fmt.Errorf("docker run failed: %w", err)
	}

	return nil
}

func runDockerContainer(absOutputJSON string, containerArgs []string) error {

	outputDir := filepath.Dir(absOutputJSON)
	outputFilename := filepath.Base(absOutputJSON)

	scriptDir := filepath.Join(getProjectRoot(), "florence_extractor", dockerDir)

	if !dockerImageExists(imageName) {
		logPrintf("Image '%s' not found. Building...\n", imageName)
		if err := dockerComposeBuild(scriptDir); err != nil {
			return fmt.Errorf("failed to build image: %w", err)
		}
		logPrintln()
	}

	videoGID := getGroupID("video", 44)
	renderGID := getGroupID("render", 0)

	logPrintln("Detected GPU groups:")
	logPrintf("  video GID: %d\n", videoGID)
	if renderGID > 0 {
		logPrintf("  render GID: %d\n", renderGID)
	} else {
		logPrintln("  render GID: not found")
	}

	if dockerDir == "docker/cuda" {
		logPrintln("NVIDIA GPU: Using CUDA and --gpus all")
	} else {
		logPrintln("Intel GPU: Using container's built-in drivers")
	}

	if err := os.MkdirAll(outputDir, 0755); err != nil {
		return fmt.Errorf("failed to create output directory: %w", err)
	}

	logPrintf("Output directory: %s\n", outputDir)
	logPrintf("Output file: %s\n\n", outputFilename)

	fullContainerArgs := append(containerArgs, "--output_json_file", "/output/"+outputFilename)

	// Pass the exact same outputDir that is being bind-mounted to docker!
	cookieFile, err := getCookiesPath(outputDir)
	if err != nil {
		return err
	}
	if cookieFile != "" {
		fullContainerArgs = append(fullContainerArgs, "--cookies_file", "/output/yt_cookies.txt")
	}

	args := buildDockerRunArgs(imageName, outputDir, videoGID, renderGID, fullContainerArgs, cookieFile)

	cmd := exec.Command("docker", args...)
	cmd.Stdout = getLogWriter()
	cmd.Stderr = getLogWriter()
	cmd.Stdin = os.Stdin

	if err := cmd.Run(); err != nil {
		return fmt.Errorf("docker run failed: %w", err)
	}

	if _, err := os.Stat(absOutputJSON); err == nil {
		logPrintf("\nMatches details saved to: %s\n", absOutputJSON)
	}

	return nil
}

func getProjectRoot() string {
	dir, err := os.Getwd()
	if err != nil {
		return "."
	}

	for {
		if _, err := os.Stat(filepath.Join(dir, "go.mod")); err == nil {
			return dir
		}
		parent := filepath.Dir(dir)
		if parent == dir {
			break
		}
		dir = parent
	}

	cwd, _ := os.Getwd()
	return cwd
}

func dockerImageExists(imageName string) bool {
	cmd := exec.Command("docker", "image", "inspect", imageName)
	cmd.Stdout = nil
	cmd.Stderr = nil
	return cmd.Run() == nil
}

func dockerComposeBuild(dir string) error {
	cmd := exec.Command("docker", "compose", "build")
	cmd.Dir = dir
	cmd.Stdout = os.Stdout
	cmd.Stderr = os.Stderr
	return cmd.Run()
}

func getGroupID(groupName string, defaultGID int) int {
	file, err := os.Open("/etc/group")
	if err != nil {
		return defaultGID
	}
	defer file.Close()

	scanner := bufio.NewScanner(file)
	for scanner.Scan() {
		line := scanner.Text()
		parts := strings.Split(line, ":")
		if len(parts) >= 3 && parts[0] == groupName {
			gid, err := strconv.Atoi(parts[2])
			if err == nil {
				return gid
			}
		}
	}

	return defaultGID
}

// getCropLogDir returns the host path for cropped image logs.
func getCropLogDir() string {
	return filepath.Join(config.GetProjectConfigDir(), "log")
}

func buildDockerRunArgs(imageName, outputDir string, videoGID, renderGID int, containerArgs []string, cookieFile string) []string {
	args := []string{"run", "--rm"}

	if dockerDir == "docker/cuda" {
		// Modern gLinux / Debian environments often require --privileged
		// alongside --gpus all due to strict cgroups device isolation.
		args = append(args, "--privileged", "--gpus", "all")
	} else {
		args = append(args, "--device", "/dev/dri:/dev/dri", "--group-add", strconv.Itoa(videoGID))
		if renderGID > 0 {
			args = append(args, "--group-add", strconv.Itoa(renderGID))
		}
	}

	// Mount output dir, log dir for cropped images, and live_state dir
	cropLogDir := getCropLogDir()
	os.MkdirAll(cropLogDir, 0755)
	liveStateDir := getLiveStateDir()
	os.MkdirAll(liveStateDir, 0755)

	args = append(args,
		"-v", fmt.Sprintf("%s:/output", outputDir),
		"-v", fmt.Sprintf("%s:/log", cropLogDir),
		"-v", fmt.Sprintf("%s:/live_state", liveStateDir))

	// Mapped HuggingFace Cache
    args = append(args, "-v", "/home/geonix/.config/wtt-youtube-organizer/cache:/root/.cache/huggingface")
    args = append(args, imageName)

	// Always pass --crop_output_dir so cropped images are saved
	containerArgs = append(containerArgs, "--crop_output_dir", "/log")
	args = append(args, containerArgs...)

	return args
}

// buildDockerRunArgsNoOutput builds docker run args without volume mount (no output file)
func buildDockerRunArgsNoOutput(imageName string, videoGID, renderGID int, containerArgs []string, cookieFile string) []string {
	args := []string{"run", "--rm"}

	if dockerDir == "docker/cuda" {
		// Modern gLinux / Debian environments often require --privileged
		// alongside --gpus all due to strict cgroups device isolation.
		args = append(args, "--privileged", "--gpus", "all")
	} else {
		args = append(args, "--device", "/dev/dri:/dev/dri", "--group-add", strconv.Itoa(videoGID))
		if renderGID > 0 {
			args = append(args, "--group-add", strconv.Itoa(renderGID))
		}
	}

	if cookieFile != "" {
		args = append(args, "-v", cookieFile+":/tmp/cookies.txt")
	}

	// Mapped HuggingFace Cache
    args = append(args, "-v", "/home/geonix/.config/wtt-youtube-organizer/cache:/root/.cache/huggingface")
    args = append(args, imageName)
	args = append(args, containerArgs...)

	return args
}


func getLiveStateDir() string {
	return filepath.Join(config.GetProjectConfigDir(), "live_state")
}

type liveStreamOptions struct {
	videoID         string
	stateDir        string
	intervalMinutes int
	containerArgs   []string
}

type liveProcessorDeps struct {
	runDocker     func(outputFile string, containerArgs []string) error
	importJSON    func(jsonFilePath string) error
	markEndedLive func(activeIDs []string) (int64, error)
}

func runProcessLiveStreams(containerArgs []string) error {
	return processLiveStreamsWithDeps(
		liveStreamOptions{
			videoID:         strings.TrimSpace(liveVideoID),
			stateDir:        getLiveStateDir(),
			intervalMinutes: liveIntervalMinutes,
			containerArgs:   containerArgs,
		},
		liveProcessorDeps{
			runDocker:     runDockerContainer,
			importJSON:    importer.ImportMatchesFromJSON,
			markEndedLive: importer.MarkEndedLiveVideosProcessingFromEnv,
		},
	)
}

func shouldThrottleLiveScan(stateDir, videoID string, intervalMinutes int) bool {
	if intervalMinutes <= 0 {
		return false
	}
	data, err := os.ReadFile(filepath.Join(stateDir, videoID+".json"))
	if err != nil {
		return false
	}
	var st struct {
		LastCheckedAt int64 `json:"last_checked_at"`
	}
	if err := json.Unmarshal(data, &st); err != nil || st.LastCheckedAt <= 0 {
		return false
	}
	elapsed := time.Since(time.Unix(st.LastCheckedAt, 0))
	return elapsed < time.Duration(intervalMinutes)*time.Minute
}

func processLiveStreamsWithDeps(opts liveStreamOptions, deps liveProcessorDeps) error {
	if err := os.MkdirAll(opts.stateDir, 0755); err != nil {
		return fmt.Errorf("failed to create live state dir: %w", err)
	}
	tmpDir, err := os.MkdirTemp("", "matchfinder-live-")
	if err != nil {
		return fmt.Errorf("failed to create temp dir: %w", err)
	}
	defer os.RemoveAll(tmpDir)
	_ = os.Chmod(tmpDir, 0777)

	type liveEntry struct {
		VideoID    string `json:"video_id"`
		VideoTitle string `json:"video_title"`
	}

	var discovered []liveEntry
	explicitTarget := opts.videoID != ""
	if explicitTarget {
		discovered = []liveEntry{{VideoID: opts.videoID}}
	} else {
		discoverJSON := filepath.Join(tmpDir, "discover_live.json")
		args := append([]string{"--discover_live_streams"}, opts.containerArgs...)
		if err := deps.runDocker(discoverJSON, args); err != nil {
			return fmt.Errorf("live stream discovery failed: %w", err)
		}
		data, err := os.ReadFile(discoverJSON)
		if err != nil {
			return fmt.Errorf("failed to read discovered live streams JSON: %w", err)
		}
		if err := json.Unmarshal(data, &discovered); err != nil {
			return fmt.Errorf("failed to parse discovered live streams JSON: %w", err)
		}
	}

	var activeIDs []string
	for _, entry := range discovered {
		if entry.VideoID == "" {
			continue
		}
		if skip, reason := ShouldSkipStreamTitle(entry.VideoTitle); skip {
			logPrintf("[LIVE] Skipping %s (%s: '%s')\n", entry.VideoID, reason, entry.VideoTitle)
			continue
		}
		activeIDs = append(activeIDs, entry.VideoID)
	}

	if !explicitTarget && deps.markEndedLive != nil {
		if updated, err := deps.markEndedLive(activeIDs); err != nil {
			logPrintf("[LIVE] Warning marking ended live streams processing: %v\n", err)
		} else if updated > 0 {
			logPrintf("[LIVE] Marked %d ended live video(s) as 'processing'\n", updated)
		}
	}

	if len(activeIDs) == 0 {
		logPrintln("[LIVE] No active live streams to process.")
		return nil
	}

	for _, vid := range activeIDs {
		if shouldThrottleLiveScan(opts.stateDir, vid, opts.intervalMinutes) {
			logPrintf("[LIVE] Skipping %s (checked within last %dm)\n", vid, opts.intervalMinutes)
			continue
		}

		outJSON := filepath.Join(tmpDir, fmt.Sprintf("live_%s.json", vid))
		scanArgs := append([]string{
			fmt.Sprintf("--live_video=https://www.youtube.com/watch?v=%s", vid),
			"--live_state_dir", "/live_state",
		}, opts.containerArgs...)

		logPrintf("\n=== [LIVE] Scanning active stream %s ===\n", vid)
		if err := deps.runDocker(outJSON, scanArgs); err != nil {
			logPrintf("[LIVE] Error scanning %s: %v\n", vid, err)
			continue
		}

		data, err := os.ReadFile(outJSON)
		if err != nil {
			logPrintf("[LIVE] Error reading live output JSON for %s: %v\n", vid, err)
			continue
		}
		var statusCheck struct {
			IsLive     bool   `json:"is_live"`
			LiveStatus string `json:"live_status"`
		}
		_ = json.Unmarshal(data, &statusCheck)
		if !statusCheck.IsLive {
			logPrintf("[LIVE] Stream %s transitioned out of live (%s).\n", vid, statusCheck.LiveStatus)
			if !explicitTarget && deps.markEndedLive != nil {
				_, _ = deps.markEndedLive(filterOutID(activeIDs, vid))
			}
			continue
		}

		if err := deps.importJSON(outJSON); err != nil {
			logPrintf("[LIVE] Error importing matches for %s: %v\n", vid, err)
		}
	}
	return nil
}

func filterOutID(ids []string, remove string) []string {
	var out []string
	for _, id := range ids {
		if id != remove {
			out = append(out, id)
		}
	}
	return out
}

// runPeriodicRecentAlignment checks for any tournaments with Round Match entries from the last 2 days
// and aligns them against official WTT records.
func runPeriodicRecentAlignment() error {
	dbURL := os.Getenv("DATABASE_URL")
	if dbURL == "" {
		return nil
	}
	ctx, cancel := context.WithTimeout(context.Background(), 3*time.Minute)
	defer cancel()

	conn, err := pgx.Connect(ctx, dbURL)
	if err != nil {
		return fmt.Errorf("failed to connect to database for periodic alignment: %w", err)
	}
	defer conn.Close(ctx)

	count, err := importer.AlignRecentUnmatchedTournaments(ctx, conn)
	if err != nil {
		return err
	}
	if count > 0 {
		logPrintf("[PERIODIC-ALIGN] Successfully aligned %d recent tournament(s)\n", count)
	}
	return nil
}
