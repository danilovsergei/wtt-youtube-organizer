import argparse
import os
import shutil
import subprocess
import sys


# Single source of truth for both the Docker base image and PyTorch wheel index.
DEFAULT_CUDA_VERSION = "13.0.0"

RUNTIME_PY_FILES = [
    "match_start_finder.py",
    "live_stream_scanner.py",
    "prod_video_processor.py",
    "test_video_processor.py",
    "wtt_video_processor.py",
    "ocr_utils.py",
]

LORA_RUNTIME_FILES = [
    "adapter_config.json",
    "adapter_model.safetensors",
]

FFMPEG_BINARIES = [
    "ffmpeg",
    "ffprobe",
]


def pytorch_cuda_tag(cuda_version: str) -> str:
    """Map a CUDA version like '13.0.0' or '12.8' to a PyTorch wheel tag like 'cu130'."""
    value = cuda_version.strip().lower()
    if value == "cpu":
        return "cpu"
    parts = value.split(".")
    if len(parts) < 2 or not parts[0].isdigit() or not parts[1].isdigit():
        raise ValueError(
            f"Invalid CUDA version {cuda_version!r}; expected e.g. '13.0.0', '12.8', or 'cpu'."
        )
    return f"cu{parts[0]}{parts[1]}"


def build_docker_command(
    target_tag: str,
    model: str,
    cuda_version: str,
    build_context_dir: str,
    no_cache: bool = False,
) -> list[str]:
    """Construct the docker build command using the shared CUDA version config."""
    cuda_tag = pytorch_cuda_tag(cuda_version)
    if cuda_tag == "cpu":
        raise ValueError("Docker CUDA image cannot be built with --cuda cpu.")
    cmd = ["docker", "build", "--progress=plain"]
    if no_cache:
        cmd.append("--no-cache")
    cmd.extend([
        "-t", target_tag,
        "--build-arg", f"MODEL={model}",
        "--build-arg", f"CUDA_VERSION={cuda_version.strip()}",
        "--build-arg", f"PYTORCH_CUDA_TAG={cuda_tag}",
        build_context_dir,
    ])
    return cmd


def setup_local_env(root_dir: str, cuda_version: str, venv_dir: str) -> None:
    """Create or update a local Python virtualenv using the shared CUDA version and requirements."""
    req_train = os.path.join(root_dir, "ocr_extractor", "requirements-train.txt")
    if not os.path.isfile(req_train):
        raise FileNotFoundError(f"Required training requirements not found: {req_train}")

    cuda_tag = pytorch_cuda_tag(cuda_version)
    pip_bin = os.path.join(venv_dir, "bin", "pip")
    if not os.path.isfile(pip_bin):
        print(f"Creating virtual environment at {venv_dir}...")
        subprocess.run([sys.executable, "-m", "venv", venv_dir], check=True)

    index_url = f"https://download.pytorch.org/whl/{cuda_tag}"
    print(f"Installing torch and torchvision from {index_url}...")
    subprocess.run(
        [pip_bin, "install", "torch", "torchvision", "--index-url", index_url],
        check=True,
    )
    print(f"Installing training requirements from {req_train}...")
    subprocess.run([pip_bin, "install", "-r", req_train], check=True)


def find_latest_lora_checkpoint(lora_root):
    """Return the newest LoRA checkpoint directory containing adapter_config.json."""
    if not os.path.isdir(lora_root):
        return None
    checkpoints = []
    for root, _dirs, files in os.walk(lora_root):
        if "adapter_config.json" in files:
            checkpoints.append(root)
    if not checkpoints:
        return None
    checkpoints.sort(key=lambda path: os.path.getmtime(path))
    return checkpoints[-1]


def main():
    parser = argparse.ArgumentParser(
        description="OCR Extractor CUDA Docker and Local Venv Build System")
    parser.add_argument("--no-cache", action="store_true",
                        help="Force Docker to rebuild all layers")
    parser.add_argument("--model", type=str, default="mineru", choices=["mineru"],
                        help="Model variant to build image for (default: mineru)")
    parser.add_argument("--tag", type=str, default="",
                        help="Override image tag (default: geonix/wtt-stream-match-finder-cuda:<model>)")
    parser.add_argument("--cuda", type=str, default=DEFAULT_CUDA_VERSION,
                        help=f"CUDA version for base image and PyTorch wheel (default: {DEFAULT_CUDA_VERSION}; 'cpu' supported with --local-env)")
    parser.add_argument("--local-env", action="store_true",
                        help="Create or update the local Python virtualenv instead of building the Docker image")
    parser.add_argument("--venv-dir", type=str, default="",
                        help="Target virtualenv directory for --local-env (default: <repo>/qwen_venv)")
    args = parser.parse_args()

    root_dir = os.path.abspath(os.path.join(os.path.dirname(__file__), "..", "..", ".."))
    print(f"Project Root: {root_dir}")

    if args.local_env:
        venv_dir = args.venv_dir if args.venv_dir else os.path.join(root_dir, "qwen_venv")
        try:
            setup_local_env(root_dir, args.cuda, venv_dir)
            print(f"Local virtualenv ready at {venv_dir}")
        except (ValueError, subprocess.CalledProcessError) as exc:
            print(f"ERROR: Local environment setup failed: {exc}")
            sys.exit(1)
        return

    build_context_dir = os.path.join(root_dir, "docker_temp_context")
    app_src = os.path.join(root_dir, "ocr_extractor")
    config_src_path = os.path.join(app_src, "docker", "cuda")

    if os.path.exists(build_context_dir):
        shutil.rmtree(build_context_dir)
    os.makedirs(build_context_dir, exist_ok=True)

    try:
        # Stage MinerU base weights if available on host to bake them into the image
        models_stage = os.path.join(build_context_dir, "models")
        os.makedirs(models_stage, exist_ok=True)
        if args.model == "mineru":
            cache_hub = os.path.expanduser(
                "~/.config/wtt-youtube-organizer/cache/hub/"
                "models--opendatalab--MinerU2.5-Pro-2605-1.2B/snapshots"
            )
            if os.path.isdir(cache_hub):
                snaps = [
                    name for name in sorted(os.listdir(cache_hub))
                    if os.path.isdir(os.path.join(cache_hub, name))
                ]
                if snaps:
                    src_snap = os.path.join(cache_hub, snaps[0])
                    dest_model = os.path.join(models_stage, "MinerU2.5-Pro")
                    print(f"Baking MinerU base weights into Docker context from {src_snap}...")
                    os.makedirs(dest_model, exist_ok=True)
                    subprocess.run(["rsync", "-aL", f"{src_snap}/", f"{dest_model}/"], check=True)
                else:
                    print(f"WARNING: No MinerU snapshot found under {cache_hub}; image will download base weights on run.")
            else:
                print(f"WARNING: MinerU base weights cache not found at {cache_hub}; image will download base weights on run.")

        # Stage minimal runtime Python modules
        target_ext = os.path.join(build_context_dir, "ocr_extractor")
        os.makedirs(target_ext, exist_ok=True)
        for filename in RUNTIME_PY_FILES:
            src = os.path.join(app_src, filename)
            if not os.path.isfile(src):
                raise FileNotFoundError(f"Required runtime module not found: {src}")
            shutil.copy2(src, os.path.join(target_ext, filename))

        # Stage only the latest LoRA checkpoint inference files
        lora_root = os.path.join(app_src, "output", "mineru2.5-pro-1.2b-wtt-lora")
        latest_ckpt = find_latest_lora_checkpoint(lora_root)
        if latest_ckpt:
            ckpt_name = os.path.basename(latest_ckpt)
            dest_ckpt = os.path.join(
                target_ext, "output", "mineru2.5-pro-1.2b-wtt-lora", ckpt_name
            )
            os.makedirs(dest_ckpt, exist_ok=True)
            print(f"Staging latest LoRA checkpoint: {ckpt_name}")
            for filename in LORA_RUNTIME_FILES:
                src = os.path.join(latest_ckpt, filename)
                if not os.path.isfile(src):
                    raise FileNotFoundError(f"Required LoRA file not found: {src}")
                dst = os.path.join(dest_ckpt, filename)
                shutil.copy2(src, dst)
                os.chmod(dst, 0o644)
        else:
            print("WARNING: No MinerU LoRA checkpoint found; image will use base model only.")

        # Stage ffmpeg and ffprobe only (skip ffplay)
        ffmpeg_stage = os.path.join(build_context_dir, "ffmpeg")
        os.makedirs(ffmpeg_stage, exist_ok=True)
        ffmpeg_bin_dir = os.path.join(config_src_path, "ffmpeg", "bin")
        for binary in FFMPEG_BINARIES:
            src = os.path.join(ffmpeg_bin_dir, binary)
            if os.path.isfile(src):
                dst = os.path.join(ffmpeg_stage, binary)
                shutil.copy2(src, dst)
                os.chmod(dst, 0o755)
            else:
                print(f"WARNING: Optional binary not found: {src}")

        # Stage Docker build metadata, runtime requirements, and entrypoint
        req_src = os.path.join(app_src, "requirements.txt")
        if not os.path.isfile(req_src):
            raise FileNotFoundError(f"Required runtime requirements not found: {req_src}")
        shutil.copy2(req_src, os.path.join(build_context_dir, "requirements.txt"))

        for filename in ["Dockerfile", "entrypoint.sh"]:
            src = os.path.join(config_src_path, filename)
            dest = os.path.join(build_context_dir, filename)
            shutil.copy2(src, dest)
            if filename == "entrypoint.sh":
                with open(dest, "rb") as f:
                    data = f.read().replace(b"\r\n", b"\n")
                with open(dest, "wb") as f:
                    f.write(data)

        target_tag = args.tag if args.tag else f"geonix/wtt-stream-match-finder-cuda:{args.model}"
        build_cmd = build_docker_command(
            target_tag=target_tag,
            model=args.model,
            cuda_version=args.cuda,
            build_context_dir=build_context_dir,
            no_cache=args.no_cache,
        )

        print(f"Building {target_tag} (CUDA {args.cuda}) with {'no cache' if args.no_cache else 'cache enabled'}...")
        subprocess.run(build_cmd, check=True)
        print("Image build complete!")
    except (FileNotFoundError, ValueError, subprocess.CalledProcessError) as exc:
        print(f"ERROR: Docker image build failed: {exc}")
        sys.exit(1)
    finally:
        shutil.rmtree(build_context_dir, ignore_errors=True)


if __name__ == "__main__":
    main()
