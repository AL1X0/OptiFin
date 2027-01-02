#!/usr/bin/env bash
# Récupère libmpv universelle, le chargeur Vulkan et MoltenVK (gpu-next sur Mac).
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
dest_lib="$root/Vendor/mpv-lib/libmpv.2.dylib"
dest_inc="$root/Vendor/mpv-include/mpv/client.h"
vulkan_lib="$root/Vendor/vulkan/libvulkan.1.dylib"
molten_lib="$root/Vendor/vulkan/libMoltenVK.dylib"

fetch_mpv() {
  # Un dossier mpv à côté de l’umbrella header fait échouer SwiftPM.
  rm -rf "$root/Sources/OptiFinMpv/include/mpv"
  if [[ -f "$dest_lib" && -f "$dest_inc" ]]; then
    echo "libmpv déjà présente"
    return
  fi
  local url="https://github.com/jason-yau/mpv-prebuilt/releases/download/20260906162952/libmpv-0.41.0-macos-universal-lgpl-20260906162952.tar.gz"
  local sha="8fe33bfadd56a61c3e55edd3fa94f095ae2c24a39297f293d744c456db624fc4"
  local tmp src
  tmp=$(mktemp -d)
  curl -fsSL -o "$tmp/libmpv.tgz" "$url"
  echo "$sha  $tmp/libmpv.tgz" | shasum -a 256 -c -
  tar -xzf "$tmp/libmpv.tgz" -C "$tmp"
  src=$(echo "$tmp"/libmpv-*-macos-universal-lgpl-*)
  mkdir -p "$root/Vendor/mpv-lib" "$root/Vendor/mpv-include"
  cp "$src/lib/libmpv.2.dylib" "$dest_lib"
  rm -rf "$root/Vendor/mpv-include"
  cp -R "$src/include" "$root/Vendor/mpv-include"
  # Les en-têtes mpv restent dans Vendor. Les copier à côté de l’umbrella
  # OptiFinMpv.h fait échouer SwiftPM : « invalid header layout ».
  rm -rf "$root/Sources/OptiFinMpv/include/mpv"
  rm -rf "$tmp"
  lipo -info "$dest_lib"
  echo "libmpv prête"
}

fetch_vulkan() {
  if [[ -f "$vulkan_lib" && -f "$molten_lib" ]]; then
    echo "Vulkan déjà présent"
    return
  fi
  if ! command -v cmake >/dev/null; then
    echo "cmake est requis pour compiler le chargeur Vulkan" >&2
    exit 1
  fi
  local tmp molten_sha="f95765a6229cb7b915990a2890ce12ebe36a730b021545d3d52ae69ce4c4024e"
  tmp=$(mktemp -d)
  curl -fsSL -o "$tmp/MoltenVK-macos.tar" "https://github.com/KhronosGroup/MoltenVK/releases/download/v1.4.2/MoltenVK-macos.tar"
  echo "$molten_sha  $tmp/MoltenVK-macos.tar" | shasum -a 256 -c -
  tar -xf "$tmp/MoltenVK-macos.tar" -C "$tmp"
  mkdir -p "$root/Vendor/vulkan"
  cp "$tmp/MoltenVK/MoltenVK/dynamic/dylib/macOS/libMoltenVK.dylib" "$molten_lib"
  git clone --depth 1 --branch vulkan-sdk-1.4.370.0 https://github.com/KhronosGroup/Vulkan-Loader.git "$tmp/Vulkan-Loader"
  cmake -S "$tmp/Vulkan-Loader" -B "$tmp/loader-build" \
    -DCMAKE_BUILD_TYPE=Release \
    -DCMAKE_OSX_ARCHITECTURES="arm64;x86_64" \
    -DCMAKE_OSX_DEPLOYMENT_TARGET=12.0 \
    -DUPDATE_DEPS=ON -DBUILD_TESTS=OFF
  cmake --build "$tmp/loader-build" --config Release -j "$(sysctl -n hw.ncpu)"
  cp "$tmp/loader-build/loader/libvulkan.1.dylib" "$vulkan_lib"
  rm -rf "$tmp"
  lipo -info "$molten_lib"
  lipo -info "$vulkan_lib"
  echo "Vulkan prêt"
}

fetch_mpv
fetch_vulkan
