#!/bin/bash
# Build the orchestrator-agent Docker image
#
# Usage: ./docker/orchestrator/build.sh

set -e

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
IMAGE_NAME="orchestrator-agent"

echo "Building $IMAGE_NAME..."
docker build -t "$IMAGE_NAME" "$SCRIPT_DIR"

echo ""
echo "Done! You can now use the image with:"
echo "  docker sandbox run --template $IMAGE_NAME -w /path/to/project claude"
