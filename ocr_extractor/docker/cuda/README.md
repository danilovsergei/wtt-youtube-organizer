# MinerU Extractor - CUDA Docker Environment

CUDA Docker setup for the MinerU 2.5-Pro (1.2B) score extractor.

## Initial setup (one-time)

### 1. Install NVIDIA Container Toolkit (Ubuntu/Debian)

1. Add the NVIDIA package repositories:
```bash
curl -fsSL https://nvidia.github.io/libnvidia-container/gpgkey | sudo gpg --dearmor -o /usr/share/keyrings/nvidia-container-toolkit-keyring.gpg
curl -s -L https://nvidia.github.io/libnvidia-container/stable/deb/nvidia-container-toolkit.list | sed 's#deb https://#deb [signed-by=/usr/share/keyrings/nvidia-container-toolkit-keyring.gpg] https://#g' | sudo tee /etc/apt/sources.list.d/nvidia-container-toolkit.list
```

2. Install the toolkit:
```bash
sudo apt-get update
sudo apt-get install -y nvidia-container-toolkit
```

3. Configure Docker cgroups (only if GPU passthrough fails):
Some Linux setups require disabling legacy cgroups in `nvidia-container-runtime` so systemd cgroup isolation does not block GPU passthrough:
```bash
sudo sed -i 's/^#no-cgroups = false/no-cgroups = true/;' /etc/nvidia-container-runtime/config.toml
```

4. Apply to Docker daemon:
```bash
sudo nvidia-ctk runtime configure --runtime=docker
sudo systemctl restart docker
```

5. Verify installation:
```bash
docker run --rm --gpus all ubuntu nvidia-smi
```
If this prints your GPU table, Docker GPU access works.

### 2. Build the Docker image

From `ocr_extractor/docker/cuda/`:
```bash
# Default: builds MinerU 2.5-Pro image
python3 build.py

# Or explicitly specify model:
python3 build.py --model mineru
```
This builds and tags the image as `geonix/wtt-stream-match-finder-cuda:mineru`.

`build.py` reads `DEFAULT_CUDA_VERSION` (overridable via `--cuda <version>`) for both the CUDA runtime base image and the PyTorch wheel index, and also supports `--local-env` to create or update `qwen_venv/` with `ocr_extractor/requirements-train.txt`. It stages a minimal runtime context with Deno, PyTorch, `ocr_extractor/requirements.txt`, and the six runtime Python modules (`match_start_finder.py`, `live_stream_scanner.py`, `prod_video_processor.py`, `test_video_processor.py`, `wtt_video_processor.py`, `ocr_utils.py`). When present on the host, it also bakes:

- `MinerU2.5-Pro` base weights from `~/.config/wtt-youtube-organizer/cache/hub/models--opendatalab--MinerU2.5-Pro-2605-1.2B/snapshots/<first-sorted-snapshot>/` into `/app/models/MinerU2.5-Pro`
- The latest LoRA checkpoint (`adapter_config.json` and `adapter_model.safetensors`) from `ocr_extractor/output/mineru2.5-pro-1.2b-wtt-lora/` (`ocr_extractor/output/` is untracked in git)
- `ffmpeg` and `ffprobe` from `ocr_extractor/docker/cuda/ffmpeg/bin/` into `/usr/local/bin/`

`entrypoint.sh` installs/updates `yt-dlp` on every container start and verifies it matches the latest GitHub release tag, so container runs require internet access. For local Python setup, retraining (`./train_mineru.sh` from `ocr_extractor/`), and ML unit tests (`./ocr_extractor/verify_ml.sh` from the repository root), see [../../README.md](../../README.md).

## Regular usage

The Go CLI runs this container automatically when it detects an NVIDIA GPU, or you can invoke it directly:

```bash
docker run --rm --privileged --gpus all \
  -v /tmp:/output \
  geonix/wtt-stream-match-finder-cuda:mineru \
  --youtube_video "https://www.youtube.com/watch?v=PRYIR0Ays1w" \
  --output_json_file /output/results.json \
  --cuda_device_id 0
```

### Multi-GPU systems

On hosts with multiple NVIDIA GPUs, `matchfinder` requires `--cuda_device_id` explicitly. When invoking the container directly, `match_start_finder.py` accepts `--cuda_device_id <index>` (defaulting to `None`).
