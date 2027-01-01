$ErrorActionPreference='Stop'
Set-Location "$PSScriptRoot/../.."
$env:CARGO_HOME="$PWD/toolchain/p4/cargo"
$env:RUSTUP_HOME="$PWD/toolchain/p4/rustup"
$ndk="$PWD/toolchain/sdk/ndk/27.2.12479018"
$bin="$ndk/toolchains/llvm/prebuilt/windows-x86_64/bin"
$env:PATH="$env:CARGO_HOME/bin;$bin;$ndk/shader-tools/windows-x86_64;$env:PATH"
$env:CARGO_TARGET_AARCH64_LINUX_ANDROID_LINKER="$bin/aarch64-linux-android26-clang.cmd"
$env:CC_aarch64_linux_android=$env:CARGO_TARGET_AARCH64_LINUX_ANDROID_LINKER
$env:AR_aarch64_linux_android="$bin/llvm-ar.exe"
$env:CARGO_TARGET_AARCH64_LINUX_ANDROID_RUSTFLAGS='-C link-arg=-Wl,-z,max-page-size=16384'
python native-p4/npu-speech/prepare.py
if ($LASTEXITCODE) {exit 1}
Set-Location toolchain/p4/speech
cargo build --offline --release --lib --target aarch64-linux-android -j 6
exit $LASTEXITCODE
