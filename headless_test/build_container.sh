#!/bin/bash
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
cd "$SCRIPT_DIR"
docker build -t flutter_linux_builder -f Dockerfile.linux . > docker_build.log 2>&1
echo "Finished" > status.log

