#!/bin/bash

# Enable strict error handling
set -euo pipefail

echo "======================================================"
echo " Starting Submodule Compilation on Amazon Linux 2023  "
echo "======================================================"

# Install System Dependencies (including Node.js for the frontend)
echo "🛠️ Installing AL2023 OS dependencies..."
dnf install -y gcc openssl-devel tar gzip git pkgconfig nodejs24 nodejs24-npm unzip
alternatives --set node /usr/bin/node-24

PROTOC_VER="29.3"
ARCH=$(uname -m)
[ "$ARCH" = "aarch64" ] && PROTOC_ARCH="aarch_64" || PROTOC_ARCH="x86_64"

curl -sSL "https://github.com/protocolbuffers/protobuf/releases/download/v${PROTOC_VER}/protoc-${PROTOC_VER}-linux-${PROTOC_ARCH}.zip" -o /tmp/protoc.zip
unzip -q /tmp/protoc.zip -d /usr/local bin/protoc 'include/*'
rm /tmp/protoc.zip

# Verify the payload environment variable exists
if [ -z "${TARGET_REF:-}" ]; then
    echo "❌ ERROR: TARGET_REF environment variable is not set."
    echo "Ensure the workflow passes the payload value to Docker."
    exit 1
fi

echo "📦 Target branch and submodule: $TARGET_REF"

# Prepare the Git workspace
git config --global --add safe.directory /workspace

# Fetch branches and checkout the target branch
echo "🔄 Fetching repository and checking out branch '$TARGET_REF'..."
git fetch --all --tags
git checkout "$TARGET_REF"

# Initialize and pull the submodule code now that we are on the correct branch
echo "📥 Initializing and updating submodules..."
git submodule update --init --recursive

# Mark the newly created submodule directory as safe
git config --global --add safe.directory "/workspace/$TARGET_REF"

# Navigate into the submodule
if [ ! -d "$TARGET_REF" ]; then
    echo "❌ ERROR: Submodule directory '$TARGET_REF' not found after checkout!"
    exit 1
fi

cd "$TARGET_REF"

# Install Rust
echo "🦀 Installing Rust via rustup..."
curl --proto '=https' --tlsv1.2 -sSf https://sh.rustup.rs | sh -s -- -y
source "$HOME/.cargo/env"

# Checkout the tag we need to build
echo "🏷️ Checking out tranquil-pds release tag..."
git fetch origin --tags
git checkout v0.10.0 2>/dev/null || git checkout 0.10.0

# 1. Build tranquil-pds frontend
if [ ! -d "frontend" ]; then
    echo "❌ ERROR: frontend/ directory not found!"
    exit 1
fi

echo "🌐 Building tranquil-pds frontend..."
pushd frontend > /dev/null
if [ -f "pnpm-lock.yaml" ]; then
    npm install -g pnpm
    pnpm install --frozen-lockfile
    pnpm run build
elif [ -f "package-lock.json" ]; then
    npm ci
    npm run build
else
    npm install
    npm run build
fi
popd > /dev/null

# 2. Compile tranquil-pds backend
echo "🏗️ Starting cargo build inside $TARGET_REF..."
echo "⏳ This may take a while..."
SQLX_OFFLINE=true cargo build --release -p tranquil-server

# Process the Outputs
echo "✅ Builds completed! Moving artifacts to output folder..."
mkdir -p ../output_binaries

# Copy backend binary
BIN_PATH=""
if [ -f "target/release/tranquil-server" ]; then
    BIN_PATH="target/release/tranquil-server"
elif [ -f "target/release/tranquil-pds" ]; then
    BIN_PATH="target/release/tranquil-pds"
fi

if [ -n "$BIN_PATH" ]; then
    cp "$BIN_PATH" ../output_binaries/tranquil-pds
    chmod +x ../output_binaries/tranquil-pds
    echo "🎉 Success! Binary saved to output_binaries/tranquil-pds"
else
    echo "❌ ERROR: tranquil-server / tranquil-pds binary not found in target/release/!"
    exit 1
fi

# Package frontend static assets
FRONTEND_DIST=""
if [ -d "frontend/dist" ]; then
    FRONTEND_DIST="frontend/dist"
elif [ -d "frontend/build" ]; then
    FRONTEND_DIST="frontend/build"
fi

if [ -n "$FRONTEND_DIST" ]; then
    tar -czf ../output_binaries/tranquil-pds-frontend.tar.gz -C "$FRONTEND_DIST" .
    echo "🎉 Success! Frontend assets saved to output_binaries/tranquil-pds-frontend.tar.gz"
else
    echo "❌ ERROR: Built frontend directory (frontend/dist or frontend/build) not found!"
    exit 1
fi

# Write release tag
echo "${TARGET_REF}-$(git rev-parse --short HEAD)" > ../output_binaries/release_tag.txt
