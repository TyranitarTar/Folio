$env:CARGO_HOME="$PWD/toolchain/p4/cargo"
$env:RUSTUP_HOME="$PWD/toolchain/p4/rustup"
$env:PATH="$env:CARGO_HOME/bin;$PWD/toolchain/sdk/ndk/27.2.12479018/shader-tools/windows-x86_64;$env:PATH"
Set-Location toolchain/p4/speech
cargo build --offline --release --lib -j 6
