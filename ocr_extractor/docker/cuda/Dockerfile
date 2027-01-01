ARG CUDA_VERSION
FROM nvidia/cuda:${CUDA_VERSION}-runtime-ubuntu24.04

# Prevent interactive prompts during apt-get
ENV DEBIAN_FRONTEND=noninteractive
ENV PYTHONUNBUFFERED=1

# Install runtime dependencies only
RUN apt-get update && apt-get install -y --no-install-recommends \
    python3-pip \
    curl \
    unzip \
    ca-certificates \
    && rm -rf /var/lib/apt/lists/*

# Install Deno (required by yt-dlp JS challenge solving)
RUN curl -fsSL https://deno.land/x/install/install.sh | sh
ENV DENO_INSTALL="/root/.deno"
ENV PATH="$DENO_INSTALL/bin:$PATH"

WORKDIR /app

# Install CUDA PyTorch FIRST so later packages don't pull CPU PyTorch first
ARG PYTORCH_CUDA_TAG
COPY requirements.txt /tmp/requirements.txt
RUN pip3 install --no-cache-dir --break-system-packages \
    torch torchvision --index-url https://download.pytorch.org/whl/${PYTORCH_CUDA_TAG} && \
    pip3 install --no-cache-dir --break-system-packages -r /tmp/requirements.txt && \
    rm /tmp/requirements.txt

ENV HF_HOME="/root/.cache/huggingface"
ENV HF_HUB_OFFLINE=0

ARG MODEL=mineru
ENV WTT_MODEL=$MODEL

# Copy baked model weights, ffmpeg/ffprobe, and minimal runtime code
COPY models /app/models/
COPY ffmpeg/ /usr/local/bin/
COPY ocr_extractor /app/ocr_extractor/

# Create output directory
RUN mkdir -p /output

# Entrypoint setup
COPY entrypoint.sh /entrypoint.sh
RUN chmod +x /entrypoint.sh

ENTRYPOINT ["/entrypoint.sh"]
