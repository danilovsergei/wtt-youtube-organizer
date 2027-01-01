# MinerU Scoreboard Extractor (`ocr_extractor/`)

Extracts scoreboard state and match start timestamps from WTT broadcast streams using a fine-tuned `opendatalab/MinerU2.5-Pro-2605-1.2B` model with LoRA adapters.

## Overview

- The 1.2B model runs in `bfloat16` during inference (`prod_video_processor.py`).
- Before calling the model, an OpenCV structure gate (`variance < 800 and edge_density < 0.02`) rejects empty crowd frames. For remaining non-scoreboard frames (empty tables, celebrations), the fine-tuned model outputs `{}` to avoid hallucinated scores.
- Player names are transcribed with pipe delimiters (for example `W|E|N| |R|U|I|B|O`) so the language model does not autocorrect foreign spellings.
- Before inference, crops go through luminance CLAHE contrast expansion, a 2.0x horizontal stretch, and 28px patch-grid alignment (height 112, width multiple of 28).

## Initial setup (one-time)

### Option A: Docker image (production)

Build the CUDA image once from `ocr_extractor/docker/cuda/` (see [docker/cuda/README.md](docker/cuda/README.md) for NVIDIA Container Toolkit setup and what `build.py` bakes in):

```bash
cd ocr_extractor/docker/cuda
python3 build.py --model mineru
```

`wtt-youtube-organizer matchfinder` runs this image with `--gpus all` using the baked `/app/models/MinerU2.5-Pro` base weights and the latest `adapter_model.safetensors` LoRA checkpoint.

### Option B: Local Python environment (training and local runs)

From the repository root (both `train_mineru.sh` and `verify_ml.sh` expect `qwen_venv/` at the repo root):

```bash
python3 ocr_extractor/docker/cuda/build.py --local-env
source qwen_venv/bin/activate
```

`build.py` reads the shared default CUDA version (`DEFAULT_CUDA_VERSION`), derives the matching PyTorch wheel index, and installs `ocr_extractor/requirements-train.txt`. Override the target with `--cuda <version>` (for example `--cuda 12.8.0` or `--cuda cpu`) or `--venv-dir <path>`.

## Regular workflows

### Train or fine-tune MinerU LoRA

```bash
cd ocr_extractor
./train_mineru.sh
# or: python3 train_mineru.py
```

`train_mineru.sh` builds JSON train/validation datasets from `test_data_sample.csv` (grouped 85/15 split via `prepare_dataset.py`), runs LoRA SFT training with `ms-swift` (`--lora_rank 8 --lora_alpha 32 --num_train_epochs 3`), and writes checkpoints to `output/mineru2.5-pro-1.2b-wtt-lora/`.

### Add new training data

Extract and augment negative (empty) frames:

```bash
cd ocr_extractor
python3 add_empty_frames.py /path/to/empty_crops/
```

If omitted, `add_empty_frames.py` defaults to `~/empty_frames`.

Mine targeted positive frames from a broadcast (from the repository root, with `GEMINI_API_KEY` set):

```bash
python3 ocr_extractor/testing/generate_golden_testdata.py \
    --video "https://www.youtube.com/watch?v=VIDEO_ID" \
    --output_dir /tmp/frames_matchup \
    --append_csv ocr_extractor/test_data_sample.csv \
    --target_p1 "SOME OPPONENT" \
    --target_p2 "OVTCHAROV" \
    --override_p1 "SOME OPPONENT" \
    --override_p2 "DIMITRIJ OVTCHAROV" \
    --max_append 15
```

`--append_csv` copies raw images into `ocr_extractor/testdata/` only. `prepare_dataset.py` expects matching enhanced images in `ocr_extractor/testdata_enhanced/` and raises `FileNotFoundError` if any are missing.

### Run `match_start_finder.py` locally

```bash
cd ocr_extractor

# YouTube video
python3 match_start_finder.py --youtube_video "https://www.youtube.com/watch?v=PRYIR0Ays1w"

# Local video file
python3 match_start_finder.py --local_video "/path/to/video.mp4" \
    --video_id "i8OS-w44mrQ" \
    --video_title "WTT Star Contender Bangkok 2026 Day 1"

# Hermetic golden-dataset mode (no ML or video downloads)
python3 match_start_finder.py \
    --youtube_video hJXfBULLDro \
    --test_golden_dataset testing/frames_hJXfBULLDro/hJXfBULLDro_golden.json \
    --output_json_file hermetic_output.json
```

## Tests

From the repository root:

```bash
./ocr_extractor/verify_ml.sh
# or via the unified runner:
./verify_all.sh --suite ml_extractor
```

To run the individual unittest modules from `ocr_extractor/`:

```bash
python3 -m unittest ocr_utils_test.py prod_video_processor_test.py match_start_finder_test.py live_stream_scanner_test.py docker/cuda/build_test.py
```
