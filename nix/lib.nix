{ lib }:

{
  artifactSystemFor = targetSystem:
    if targetSystem == "x86_64-linux" then "linux-x86_64-musl-static"
    else if targetSystem == "aarch64-linux" then "linux-aarch64-musl-static"
    else if targetSystem == "armv7l-linux" then "linux-armv7-musleabihf-static"
    else if targetSystem == "aarch64-darwin" then "macos-aarch64"
    else if targetSystem == "x86_64-darwin" then "macos-x86_64"
    else "${targetSystem}-musl-static";

  dockerArchitectureFor = targetSystem:
    if targetSystem == "x86_64-linux" then "amd64"
    else if targetSystem == "aarch64-linux" then "arm64"
    else if targetSystem == "armv7l-linux" then "arm"
    else null;

  qemuFor = targetSystem:
    if targetSystem == "aarch64-linux" then "qemu-aarch64"
    else if targetSystem == "armv7l-linux" then "qemu-arm"
    else null;
}
