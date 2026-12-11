# Versions and checksums of what the Apple app is built from. Sourced by
# scripts/build-apple.sh. Change a version only together with its checksum,
# computed from the file you downloaded and checked.

# gomobile, which builds node/mobile into OutpostCore.xcframework.
GOMOBILE_VERSION=v0.0.0-20261210021432-8278c22f72ca

# libkiwix and libzim (with Xapian), built by Kiwix for Apple systems.
# GPL-3.0-or-later; see app/LICENSE.
COREKIWIX_VERSION=14.2.1-2
COREKIWIX_URL="https://download.kiwix.org/release/libkiwix/libkiwix_xcframework-${COREKIWIX_VERSION}.tar.gz"
COREKIWIX_SHA256=14820648788dddc3df8a89ff0820af60d7efc1cfda6c83602989455263ee1561

# llama.cpp, which runs the assistant's models on the device. MIT.
LLAMA_TAG=b13146
LLAMA_URL="https://github.com/ggml-org/llama.cpp/releases/download/${LLAMA_TAG}/llama-${LLAMA_TAG}-xcframework.zip"
LLAMA_SHA256=c28174b5cec0a4b56c2cb82f46d33edfbff1eb8616fe3b880c77debab5bbef7f

# A 19 MB model for the app's tests of the model runner (not shipped): one of
# llama.cpp's own test models, from Andrej Karpathy's tinyllamas (MIT).
TEST_MODEL_URL="https://huggingface.co/ggml-org/tiny-llamas/resolve/99dd1a73db5a37100bd4ae633f4cfce6560e1567/stories15M-q4_0.gguf"
TEST_MODEL_SHA256=6151b1929d7f5aa3385d9ddef3393e55587c0a55de661562322bc51dfda93a04
